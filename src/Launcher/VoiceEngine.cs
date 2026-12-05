using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Threading;
using Concentus.Enums;
using Concentus.Structs;

namespace AlyxMP
{
    enum VoiceTransportMode
    {
        Disabled = 0,
        Probing = 1,
        UdpDirect = 2,
        TcpRelay = 3,
        Hybrid = 4,
    }

    /// <summary>Snapshot of user-facing voice settings passed into <see cref="VoiceEngine.ApplyConfig"/>.</summary>
    sealed class VoiceConfig
    {
        public bool Enabled { get; set; }
        public bool Muted { get; set; }
        public bool Positional { get; set; } = true;
        public bool RadioMode { get; set; }
        public bool PushToTalk { get; set; }
        public int PttVirtualKey { get; set; } = 0x56;    // 'V'
        public float VadThreshold { get; set; } = 0.015f; // normalized RMS (0.002 .. 0.25)
        public float OutputVolume { get; set; } = 1.0f;   // 0.0 .. 2.0
        public float MicGain { get; set; } = 1.0f;        // 0.2 .. 4.0
        public int Bitrate { get; set; } = 28000;         // 12000 .. 64000 bps
        public int InputDeviceIndex { get; set; } = -1;   // -1 = Windows default (WAVE_MAPPER)
        public int OutputDeviceIndex { get; set; } = -1;  // -1 = Windows default (WAVE_MAPPER)
    }

    /// <summary>
    /// Positional Opus voice engine for AlyxMP (net48, pure managed Concentus + winmm.dll P/Invoke).
    /// Zero audio devices, zero sockets, and zero threads are allocated while <see cref="Enabled"/> is false.
    /// Supports direct UDP voice with automatic 2.5s fallback to TCP <see cref="Msg.Voice"/> relay.
    /// </summary>
    sealed class VoiceEngine : IDisposable
    {
        public const int SampleRate = 48000;
        public const int FrameSamples = 960;           // 20 ms at 48 kHz
        public const int MonoFrameBytes = FrameSamples * 2;
        public const int StereoFrameBytes = FrameSamples * 4;
        public const int HeaderSize = 5;               // [uint16 senderId LE][uint16 seq LE][uint8 flags]
        public const int MaxPacketBytes = 1500;

        public const byte FlagRadio = 0x01;            // non-positional radio/global voice
        public const byte FlagProbe = 0x02;            // lightweight UDP NAT discovery / keepalive (no opus payload)
        public const byte FlagEndOfTalk = 0x04;        // speaker finished talkspurt (suppress PLC tail)

        // Spatial audio curve in Source 2 world units (~39.37 units/meter)
        public const double FullGainDistance = 140.0;  // ~3.5 m: crisp full volume
        public const double MaxAudibleDistance = 1600.0; // ~40 m: smoothly reaches 0

        const int CaptureBufferCount = 5;              // 100 ms ring
        const int PlayBufferCount = 4;                 // 80 ms ring
        const int JitterSlots = 16;                    // power-of-two ring per remote speaker
        const int JitterTargetFrames = 2;              // 40 ms jitter buffer target
        const int JitterResetGapMs = 300;
        const int MaxPlcFrames = 5;                    // 100 ms max packet-loss concealment
        const double UdpFallbackSeconds = 2.5;
        const double UdpPeerTimeoutSeconds = 10.0;
        const int DeviceRetryDelayMs = 3000;

        // ---- Callbacks & events ----
        /// <summary>Client -> Host TCP fallback (or Host broadcast fallback when <see cref="SendTcpVoiceToPeer"/> is null).</summary>
        public Action<byte[]> SendTcpVoice { get; set; }
        /// <summary>Host -> specific peer TCP relay for peers without live direct UDP.</summary>
        public Action<int, byte[]> SendTcpVoiceToPeer { get; set; }
        /// <summary>Diagnostic log callback.</summary>
        public Action<string> Log { get; set; }
        /// <summary>Normalized local microphone level (0..1) for UI level meters (~20 Hz while enabled).</summary>
        public Action<float> LevelChanged { get; set; }
        /// <summary>Fires when any player (local or remote id) starts or stops speaking.</summary>
        public Action<int, bool> SpeakingChanged { get; set; }
        /// <summary>Fires when transport mode, active status, mute, or audio devices change.</summary>
        public Action StatusChanged { get; set; }
        /// <summary>Fires when the local UDP socket binds a port (so Session can send VoiceControl).</summary>
        public Action<int> UdpPortBound { get; set; }

        // ---- Configuration state (thread-safe volatile/atomic access) ----
        readonly object lifecycleLock = new object();
        bool disposed;
        volatile bool enabled;
        volatile bool running;
        volatile bool muted;
        volatile bool positional = true;
        volatile bool radioMode;
        volatile bool pushToTalk;
        volatile bool manualPttDown;
        volatile bool loopbackTest;
        volatile int pttVirtualKey = 0x56;
        volatile float vadThreshold = 0.015f;
        volatile float outputVolume = 1.0f;
        volatile float micGain = 1.0f;
        volatile int bitrate = 28000;
        int inputDeviceIndex = -1;
        int outputDeviceIndex = -1;

        // ---- Session / Transport state ----
        volatile bool isHost;
        volatile int localPlayerId = 1;
        int requestedUdpPort = -1;
        volatile int localUdpPort;
        volatile int transportMode = (int)VoiceTransportMode.Disabled;

        readonly object udpLock = new object();
        UdpClient udpClient;
        IPEndPoint hostUdpEndPoint;
        uint clientUdpToken;
        DateTime udpProbeStartedUtc;
        DateTime lastHostUdpRxUtc;
        DateTime lastProbeSentUtc;
        volatile bool clientUdpLive;
        bool fallbackLogged;

        readonly ConcurrentDictionary<int, PeerNet> peers = new ConcurrentDictionary<int, PeerNet>();

        // ---- Spatial pose state ----
        readonly object localPoseLock = new object();
        PoseState localPose = new PoseState();
        readonly ConcurrentDictionary<int, PoseState> remotePoses = new ConcurrentDictionary<int, PoseState>();

        // ---- Speaker jitter & decoder streams ----
        readonly ConcurrentDictionary<int, SpeakerStream> speakers = new ConcurrentDictionary<int, SpeakerStream>();

        // ---- Worker threads & lifetime signals ----
        ManualResetEvent stopEvent;
        Thread captureThread;
        Thread playThread;
        Thread udpThread;
        int txSeq;
        volatile bool localSpeaking;
        volatile float lastMicLevel;

        // ---- Telemetry counters ----
        long packetsSentUdp, packetsSentTcp, packetsReceivedUdp, packetsReceivedTcp, packetsLost;
        volatile string activeInputName = "-";
        volatile string activeOutputName = "-";

        // ---- Public properties ----
        public bool Enabled
        {
            get => enabled;
            set
            {
                var ev = new LifecycleEvents { NotifyStatus = true };
                lock (lifecycleLock)
                {
                    if (disposed || enabled == value) return;
                    enabled = value;
                    if (value) StartEngineLocked(ev);
                    else StopEngineLocked(ev);
                }
                FlushLifecycleEvents(ev);
            }
        }

        public bool Muted
        {
            get => muted;
            set => SetMuted(value);
        }

        public bool Positional
        {
            get => positional;
            set { positional = value; NotifyStatus(); }
        }

        public bool RadioMode
        {
            get => radioMode;
            set { radioMode = value; NotifyStatus(); }
        }

        public bool PushToTalk
        {
            get => pushToTalk;
            set { pushToTalk = value; NotifyStatus(); }
        }

        public int PttVirtualKey
        {
            get => pttVirtualKey;
            set => pttVirtualKey = value;
        }

        public float VadThreshold
        {
            get => vadThreshold;
            set => vadThreshold = Clamp(value, 0.002f, 0.35f);
        }

        public float OutputVolume
        {
            get => outputVolume;
            set => outputVolume = Clamp(value, 0f, 2f);
        }

        public float MicGain
        {
            get => micGain;
            set => micGain = Clamp(value, 0.2f, 4f);
        }

        public int Bitrate
        {
            get => bitrate;
            set => bitrate = Math.Max(12000, Math.Min(64000, value));
        }

        public bool LoopbackTest
        {
            get => loopbackTest;
            set => loopbackTest = value;
        }

        public int InputDeviceIndex
        {
            get => inputDeviceIndex;
            set => SetDevices(value, outputDeviceIndex);
        }

        public int OutputDeviceIndex
        {
            get => outputDeviceIndex;
            set => SetDevices(inputDeviceIndex, value);
        }

        public bool IsHost => isHost;
        public int LocalPlayerId => localPlayerId;
        public int LocalUdpPort => localUdpPort;
        public VoiceTransportMode TransportMode => (VoiceTransportMode)transportMode;
        public bool IsLocalSpeaking => localSpeaking;
        public float LastMicLevel => lastMicLevel;
        public string ActiveInputName => activeInputName;
        public string ActiveOutputName => activeOutputName;
        public long PacketsSentUdp => Interlocked.Read(ref packetsSentUdp);
        public long PacketsSentTcp => Interlocked.Read(ref packetsSentTcp);
        public long PacketsReceivedUdp => Interlocked.Read(ref packetsReceivedUdp);
        public long PacketsReceivedTcp => Interlocked.Read(ref packetsReceivedTcp);
        public long PacketsLost => Interlocked.Read(ref packetsLost);

        public int ActiveSpeakerCount
        {
            get
            {
                int n = 0;
                foreach (var kv in speakers)
                    if (kv.Value.IsSpeaking) n++;
                return n;
            }
        }

        public string TransportLabel
        {
            get
            {
                if (!enabled) return "Off";
                if (muted) return "Muted";
                switch (TransportMode)
                {
                    case VoiceTransportMode.UdpDirect: return "UDP";
                    case VoiceTransportMode.TcpRelay: return "TCP Relay";
                    case VoiceTransportMode.Hybrid: return "UDP+TCP";
                    case VoiceTransportMode.Probing: return "UDP Probing";
                    default: return "Ready";
                }
            }
        }

        // ---- Device enumeration ----
        public static IReadOnlyList<string> GetInputDevices()
        {
            var list = new List<string>();
            try
            {
                uint count = WinMm.waveInGetNumDevs();
                uint size = (uint)Marshal.SizeOf(typeof(WinMm.WAVEINCAPSW));
                for (uint i = 0; i < count; i++)
                {
                    var caps = new WinMm.WAVEINCAPSW();
                    if (WinMm.waveInGetDevCapsW((UIntPtr)i, ref caps, size) == 0 && !string.IsNullOrWhiteSpace(caps.szPname))
                        list.Add(caps.szPname.Trim());
                    else
                        list.Add("Microphone #" + (i + 1));
                }
            }
            catch (Exception) { }
            return list;
        }

        public static int ResolveDeviceIndex(IReadOnlyList<string> devices, int fallbackIndex, string savedName)
        {
            if (!string.IsNullOrEmpty(savedName) && devices != null)
            {
                for (int i = 0; i < devices.Count; i++)
                    if (string.Equals(devices[i], savedName, StringComparison.OrdinalIgnoreCase)) return i;
                for (int i = 0; i < devices.Count; i++)
                    if (devices[i].StartsWith(savedName, StringComparison.OrdinalIgnoreCase)
                        || savedName.StartsWith(devices[i], StringComparison.OrdinalIgnoreCase)) return i;
            }
            if (devices != null && fallbackIndex >= 0 && fallbackIndex < devices.Count) return fallbackIndex;
            return -1;
        }

        public static IReadOnlyList<string> GetOutputDevices()
        {
            var list = new List<string>();
            try
            {
                uint count = WinMm.waveOutGetNumDevs();
                uint size = (uint)Marshal.SizeOf(typeof(WinMm.WAVEOUTCAPSW));
                for (uint i = 0; i < count; i++)
                {
                    var caps = new WinMm.WAVEOUTCAPSW();
                    if (WinMm.waveOutGetDevCapsW((UIntPtr)i, ref caps, size) == 0 && !string.IsNullOrWhiteSpace(caps.szPname))
                        list.Add(caps.szPname.Trim());
                    else
                        list.Add("Output #" + (i + 1));
                }
            }
            catch (Exception) { }
            return list;
        }

        // ---- Configuration & control API ----
        public void ApplyConfig(VoiceConfig cfg)
        {
            if (cfg == null) return;
            muted = cfg.Muted;
            positional = cfg.Positional;
            radioMode = cfg.RadioMode;
            pushToTalk = cfg.PushToTalk;
            pttVirtualKey = cfg.PttVirtualKey;
            vadThreshold = Clamp(cfg.VadThreshold, 0.002f, 0.35f);
            outputVolume = Clamp(cfg.OutputVolume, 0f, 2f);
            micGain = Clamp(cfg.MicGain, 0.2f, 4f);
            bitrate = Math.Max(12000, Math.Min(64000, cfg.Bitrate));

            var ev = new LifecycleEvents { NotifyStatus = true };
            lock (lifecycleLock)
            {
                if (disposed) return;
                bool devicesChanged = inputDeviceIndex != cfg.InputDeviceIndex || outputDeviceIndex != cfg.OutputDeviceIndex;
                inputDeviceIndex = cfg.InputDeviceIndex;
                outputDeviceIndex = cfg.OutputDeviceIndex;

                if (cfg.Enabled && !enabled)
                {
                    enabled = true;
                    StartEngineLocked(ev);
                }
                else if (!cfg.Enabled && enabled)
                {
                    enabled = false;
                    StopEngineLocked(ev);
                }
                else if (enabled && devicesChanged)
                {
                    StopEngineLocked(ev);
                    StartEngineLocked(ev);
                }
            }
            FlushLifecycleEvents(ev);
        }

        public void SetDevices(int inputIndex, int outputIndex)
        {
            var ev = new LifecycleEvents { NotifyStatus = true };
            lock (lifecycleLock)
            {
                if (disposed) return;
                if (inputDeviceIndex == inputIndex && outputDeviceIndex == outputIndex) return;
                inputDeviceIndex = inputIndex;
                outputDeviceIndex = outputIndex;
                if (enabled)
                {
                    StopEngineLocked(ev);
                    StartEngineLocked(ev);
                }
            }
            FlushLifecycleEvents(ev);
        }

        public void SetMuted(bool mute)
        {
            if (muted == mute) return;
            muted = mute;
            if (mute) SetLocalSpeaking(false);
            NotifyStatus();
        }

        public void SetPttDown(bool down) => manualPttDown = down;

        // ---- Session & Transport Wiring API ----
        public void ConfigureSession(bool host, int myId)
        {
            isHost = host;
            localPlayerId = myId > 0 ? myId : 1;
            lock (udpLock)
            {
                clientUdpLive = false;
                fallbackLogged = false;
                lastHostUdpRxUtc = DateTime.MinValue;
                udpProbeStartedUtc = DateTime.UtcNow;
                if (host)
                {
                    hostUdpEndPoint = null;
                    clientUdpToken = 0;
                }
            }
            RefreshTransportMode();
        }

        /// <summary>
        /// Opens or configures the local UDP voice socket. When <see cref="Enabled"/> is false,
        /// records the port without allocating any socket/thread until voice is enabled.
        /// </summary>
        public int StartUdp(int localPort)
        {
            int bound;
            var ev = new LifecycleEvents();
            lock (lifecycleLock)
            {
                if (disposed) return 0;
                requestedUdpPort = localPort >= 0 ? localPort : 0;
                if (!enabled) return 0;
                bound = BindUdpLocked(requestedUdpPort, ev);
            }
            FlushLifecycleEvents(ev);
            return bound;
        }

        public void StopUdp()
        {
            Thread t = null;
            lock (lifecycleLock)
            {
                requestedUdpPort = -1;
                t = CloseUdpLocked();
            }
            JoinQuiet(t, 1000);
            RefreshTransportMode();
        }

        /// <summary>Client side: sets the host's UDP endpoint and auth token (from VoiceControl).</summary>
        public void SetUdpPeer(IPEndPoint endpoint, uint udpToken = 0)
        {
            lock (udpLock)
            {
                hostUdpEndPoint = endpoint != null ? new IPEndPoint(NormalizeIp(endpoint.Address), endpoint.Port) : null;
                clientUdpToken = endpoint != null ? udpToken : 0;
                clientUdpLive = false;
                fallbackLogged = false;
                lastHostUdpRxUtc = DateTime.MinValue;
                lastProbeSentUtc = DateTime.MinValue;
                udpProbeStartedUtc = DateTime.UtcNow;
            }
            if (enabled && endpoint != null)
            {
                var ev = new LifecycleEvents();
                lock (lifecycleLock)
                {
                    if (!disposed && enabled && udpClient == null)
                        BindUdpLocked(requestedUdpPort >= 0 ? requestedUdpPort : 0, ev);
                }
                FlushLifecycleEvents(ev);
                SendClientProbeNow();
            }
            RefreshTransportMode();
        }

        /// <summary>Host side: registers a joined client with optional expected IP and per-peer UDP auth token.</summary>
        public void RegisterPeer(int peerId, IPAddress expectedIp = null, uint udpToken = 0)
        {
            if (peerId <= 0 || peerId == localPlayerId) return;
            var peer = peers.GetOrAdd(peerId, id => new PeerNet { Id = id });
            peer.ExpectedIp = NormalizeIp(expectedIp);
            peer.UdpToken = udpToken;
            peer.UdpAuthenticated = udpToken == 0;
            if (udpToken != 0) peer.UdpEndPoint = null;
            RefreshTransportMode();
        }

        public void RemovePeer(int peerId)
        {
            peers.TryRemove(peerId, out _);
            remotePoses.TryRemove(peerId, out _);
            if (speakers.TryRemove(peerId, out var stream))
            {
                if (stream.IsSpeaking) SpeakingChanged?.Invoke(peerId, false);
            }
            RefreshTransportMode();
        }

        public void ClearPeers()
        {
            peers.Clear();
            remotePoses.Clear();
            foreach (var kv in speakers)
                if (kv.Value.IsSpeaking) SpeakingChanged?.Invoke(kv.Key, false);
            speakers.Clear();
            lock (udpLock)
            {
                hostUdpEndPoint = null;
                clientUdpToken = 0;
                clientUdpLive = false;
                fallbackLogged = false;
            }
            RefreshTransportMode();
        }

        // ---- Pose Updates ----
        public void UpdateLocalPose(string map, double x, double y, double z, double yaw) =>
            SetLocalPose(x, y, z, yaw, map, !string.IsNullOrEmpty(map) && !string.Equals(map, "startup", StringComparison.OrdinalIgnoreCase));

        public void SetLocalPose(double x, double y, double z, double yaw, string map = null, bool inLevel = true)
        {
            lock (localPoseLock)
            {
                localPose.Map = map ?? localPose.Map;
                localPose.X = x;
                localPose.Y = y;
                localPose.Z = z;
                localPose.Yaw = yaw;
                localPose.InLevel = inLevel;
                localPose.UpdatedUtc = DateTime.UtcNow;
            }
        }

        public void UpdateRemotePose(int id, string map, double x, double y, double z) =>
            UpdatePose(id, x, y, z, 0, !string.IsNullOrEmpty(map) && !string.Equals(map, "startup", StringComparison.OrdinalIgnoreCase), map);

        public void UpdatePose(int id, double x, double y, double z, double yaw, bool inLevel, string map = null)
        {
            if (id == localPlayerId)
            {
                SetLocalPose(x, y, z, yaw, map, inLevel);
                return;
            }
            var p = remotePoses.GetOrAdd(id, _ => new PoseState());
            lock (p)
            {
                if (map != null) p.Map = map;
                p.X = x;
                p.Y = y;
                p.Z = z;
                p.Yaw = yaw;
                p.InLevel = inLevel;
                p.UpdatedUtc = DateTime.UtcNow;
            }
        }

        // ---- Packet Encode / Decode / Receive ----
        public static byte[] EncodePacket(int senderId, ushort seq, byte flags, byte[] opus, int opusOffset, int opusLen)
        {
            int len = Math.Max(0, Math.Min(opusLen, MaxPacketBytes - HeaderSize));
            var buf = new byte[HeaderSize + len];
            buf[0] = (byte)(senderId & 0xFF);
            buf[1] = (byte)((senderId >> 8) & 0xFF);
            buf[2] = (byte)(seq & 0xFF);
            buf[3] = (byte)((seq >> 8) & 0xFF);
            buf[4] = flags;
            if (len > 0 && opus != null) Buffer.BlockCopy(opus, opusOffset, buf, HeaderSize, len);
            return buf;
        }

        public static bool TryDecodePacket(byte[] packet, out int senderId, out ushort seq, out byte flags, out byte[] opus)
        {
            senderId = 0; seq = 0; flags = 0; opus = null;
            if (packet == null || packet.Length < HeaderSize || packet.Length > MaxPacketBytes) return false;
            senderId = packet[0] | (packet[1] << 8);
            seq = (ushort)(packet[2] | (packet[3] << 8));
            flags = packet[4];
            int len = packet.Length - HeaderSize;
            opus = new byte[len];
            if (len > 0) Buffer.BlockCopy(packet, HeaderSize, opus, 0, len);
            return true;
        }

        /// <summary>
        /// Feed a raw TCP <see cref="Msg.Voice"/> packet received from the network.
        /// On the host, pass <paramref name="authenticatedSenderId"/> to prevent sender-ID spoofing
        /// and automatically relay to other peers (UDP where live, TCP fallback otherwise).
        /// </summary>
        public void PushRawTcpPacket(byte[] packet, int authenticatedSenderId = -1)
        {
            if (packet == null || packet.Length < HeaderSize || packet.Length > MaxPacketBytes) return;
            Interlocked.Increment(ref packetsReceivedTcp);

            int senderId = authenticatedSenderId > 0 ? authenticatedSenderId : (packet[0] | (packet[1] << 8));
            ushort seq = (ushort)(packet[2] | (packet[3] << 8));
            byte flags = packet[4];
            if ((flags & FlagProbe) != 0) return;

            if (isHost && authenticatedSenderId > 0)
            {
                // Rewrite senderId bytes cleanly before forwarding to other peers
                var fwd = new byte[packet.Length];
                Buffer.BlockCopy(packet, 0, fwd, 0, packet.Length);
                fwd[0] = (byte)(senderId & 0xFF);
                fwd[1] = (byte)((senderId >> 8) & 0xFF);
                RelayPacketFromHost(senderId, fwd);
            }

            if (!enabled) return;
            if (senderId == localPlayerId && !loopbackTest) return;

            int len = packet.Length - HeaderSize;
            var opus = new byte[len];
            if (len > 0) Buffer.BlockCopy(packet, HeaderSize, opus, 0, len);
            PushRemotePacket(senderId, seq, flags, opus);
        }

        /// <summary>Push an already-parsed Opus frame into the speaker's jitter buffer for spatial playback.</summary>
        public void PushRemotePacket(int senderId, ushort seq, byte flags, byte[] opus)
        {
            if (!enabled || disposed) return;
            if ((flags & FlagProbe) != 0) return;
            if (senderId == localPlayerId && !loopbackTest) return;
            if (opus != null && opus.Length > MaxPacketBytes - HeaderSize) return;

            var stream = speakers.GetOrAdd(senderId, id => new SpeakerStream(id));
            stream.Enqueue(seq, flags, opus ?? Array.Empty<byte>());
        }

        // ---- Lifecycle internals ----
        void StartEngineLocked(LifecycleEvents ev)
        {
            if (running) return;
            running = true;
            var runStop = new ManualResetEvent(false);
            stopEvent = runStop;

            if (requestedUdpPort >= 0 || (!isHost && hostUdpEndPoint != null))
                BindUdpLocked(requestedUdpPort >= 0 ? requestedUdpPort : 0, ev);

            captureThread = new Thread(() => CaptureLoop(runStop)) { IsBackground = true, Name = "voice-capture", Priority = ThreadPriority.AboveNormal };
            playThread = new Thread(() => PlaybackLoop(runStop)) { IsBackground = true, Name = "voice-playback", Priority = ThreadPriority.AboveNormal };
            captureThread.Start();
            playThread.Start();

            if (!isHost && hostUdpEndPoint != null)
            {
                lock (udpLock)
                {
                    udpProbeStartedUtc = DateTime.UtcNow;
                    clientUdpLive = false;
                    fallbackLogged = false;
                }
                SendClientProbeNow();
            }
            ev.RefreshTransport = true;
            LogMsg("Voice engine started (48 kHz Opus, 20 ms frames).");
        }

        void StopEngineLocked(LifecycleEvents ev)
        {
            if (!running)
            {
                transportMode = (int)VoiceTransportMode.Disabled;
                return;
            }
            running = false;
            var runStop = stopEvent;
            stopEvent = null;
            try { runStop?.Set(); } catch (Exception) { }

            var cap = captureThread; captureThread = null;
            var play = playThread; playThread = null;
            var udpT = CloseUdpLocked();

            // Workers never take lifecycleLock; only dispose runStop if both workers exited cleanly
            bool capExited = JoinQuiet(cap, 1500);
            bool playExited = JoinQuiet(play, 1500);
            JoinQuiet(udpT, 1000);
            if (capExited && playExited)
            {
                try { runStop?.Dispose(); } catch (Exception) { }
            }

            if (localSpeaking)
            {
                localSpeaking = false;
                ev.AddStoppedSpeaker(localPlayerId);
            }
            if (lastMicLevel > 0f)
            {
                lastMicLevel = 0f;
                ev.LevelZero = true;
            }
            foreach (var kv in speakers)
            {
                if (kv.Value.IsSpeaking) ev.AddStoppedSpeaker(kv.Key);
                kv.Value.Reset();
            }
            activeInputName = "-";
            activeOutputName = "-";
            transportMode = (int)VoiceTransportMode.Disabled;
            LogMsg("Voice engine stopped.");
        }

        int BindUdpLocked(int port, LifecycleEvents ev)
        {
            var oldT = CloseUdpLocked();
            JoinQuiet(oldT, 500);
            try
            {
                var client = new UdpClient(AddressFamily.InterNetwork);
                client.Client.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
                try
                {
                    // Disable Windows SIO_UDP_CONNRESET (0x9800000C) so ICMP Port Unreachable doesn't break Receive
                    client.Client.IOControl((IOControlCode)(-1744830452), new byte[] { 0, 0, 0, 0 }, null);
                }
                catch (Exception) { }

                try
                {
                    client.Client.Bind(new IPEndPoint(IPAddress.Any, port));
                }
                catch (SocketException) when (port != 0)
                {
                    // Requested port busy: fall back cleanly to an ephemeral UDP port
                    client.Client.Bind(new IPEndPoint(IPAddress.Any, 0));
                }

                int bound = ((IPEndPoint)client.Client.LocalEndPoint).Port;
                lock (udpLock)
                {
                    udpClient = client;
                    localUdpPort = bound;
                    udpProbeStartedUtc = DateTime.UtcNow;
                }

                udpThread = new Thread(() => UdpReceiveLoop(client)) { IsBackground = true, Name = "voice-udp-rx" };
                udpThread.Start();
                LogMsg($"UDP voice socket listening on port {bound}.");
                ev.BoundUdpPort = bound;
                ev.RefreshTransport = true;
                return bound;
            }
            catch (Exception ex)
            {
                LogMsg($"UDP voice bind failed ({ex.Message}); TCP relay will be used.");
                localUdpPort = 0;
                ev.RefreshTransport = true;
                return 0;
            }
        }

        void FlushLifecycleEvents(LifecycleEvents ev)
        {
            if (ev == null) return;
            if (ev.StoppedSpeaking != null)
            {
                foreach (var id in ev.StoppedSpeaking)
                    SpeakingChanged?.Invoke(id, false);
            }
            if (ev.LevelZero) LevelChanged?.Invoke(0f);
            if (ev.BoundUdpPort > 0) UdpPortBound?.Invoke(ev.BoundUdpPort);
            bool statusNotified = ev.RefreshTransport && RefreshTransportMode();
            if (ev.NotifyStatus && !statusNotified) NotifyStatus();
        }

        Thread CloseUdpLocked()
        {
            UdpClient c;
            lock (udpLock)
            {
                c = udpClient;
                udpClient = null;
                localUdpPort = 0;
                clientUdpLive = false;
            }
            try { c?.Close(); } catch (Exception) { }
            var t = udpThread;
            udpThread = null;
            return t;
        }

        // ---- UDP RX & Transport Maintenance ----
        void UdpReceiveLoop(UdpClient client)
        {
            var ep = new IPEndPoint(IPAddress.Any, 0);
            while (running)
            {
                byte[] data;
                try
                {
                    data = client.Receive(ref ep);
                }
                catch (ObjectDisposedException) { break; }
                catch (SocketException ex)
                {
                    if (!running || ex.SocketErrorCode == SocketError.Interrupted || ex.SocketErrorCode == SocketError.OperationAborted) break;
                    continue;
                }
                catch (Exception)
                {
                    if (!running) break;
                    continue;
                }

                if (data == null || data.Length < HeaderSize || data.Length > MaxPacketBytes) continue;
                int senderId = data[0] | (data[1] << 8);
                ushort seq = (ushort)(data[2] | (data[3] << 8));
                byte flags = data[4];
                var now = DateTime.UtcNow;

                if (isHost)
                {
                    if (senderId <= 1 || !peers.TryGetValue(senderId, out var peer)) continue;
                    var srcIp = NormalizeIp(ep.Address);
                    bool isProbe = (flags & FlagProbe) != 0;

                    if (peer.ExpectedIp != null && !peer.ExpectedIp.Equals(srcIp))
                        continue;

                    var normEp = new IPEndPoint(srcIp, ep.Port);
                    if (peer.UdpToken != 0)
                    {
                        if (isProbe)
                        {
                            if (data.Length != HeaderSize + 4) continue;
                            uint rxToken = (uint)(data[HeaderSize]
                                | (data[HeaderSize + 1] << 8)
                                | (data[HeaderSize + 2] << 16)
                                | (data[HeaderSize + 3] << 24));
                            if (rxToken != peer.UdpToken) continue;
                            peer.UdpAuthenticated = true;
                        }
                        else
                        {
                            var knownEp = peer.UdpEndPoint;
                            if (!peer.UdpAuthenticated || knownEp == null || !knownEp.Equals(normEp))
                                continue;
                        }
                    }

                    bool learned = peer.UdpEndPoint == null || !peer.UdpEndPoint.Equals(normEp);
                    peer.UdpEndPoint = normEp;
                    peer.LastUdpRxUtc = now;

                    if (learned || isProbe)
                    {
                        var reply = EncodeProbePacket(localPlayerId, peer.UdpToken);
                        SendUdpSafe(client, reply, peer.UdpEndPoint);
                        if (learned)
                        {
                            LogMsg($"Peer #{senderId} UDP endpoint learned ({peer.UdpEndPoint}).");
                            RefreshTransportMode();
                        }
                    }

                    if (isProbe) continue;
                    Interlocked.Increment(ref packetsReceivedUdp);
                    RelayPacketFromHost(senderId, data);

                    int len = data.Length - HeaderSize;
                    var opus = new byte[len];
                    if (len > 0) Buffer.BlockCopy(data, HeaderSize, opus, 0, len);
                    PushRemotePacket(senderId, seq, flags, opus);
                }
                else
                {
                    bool becameLive = false;
                    var srcIp = NormalizeIp(ep.Address);
                    bool isProbe = (flags & FlagProbe) != 0;
                    lock (udpLock)
                    {
                        if (hostUdpEndPoint != null && !srcIp.Equals(NormalizeIp(hostUdpEndPoint.Address)))
                            continue;
                        if (isProbe && clientUdpToken != 0 && data.Length == HeaderSize + 4)
                        {
                            uint rxToken = (uint)(data[HeaderSize]
                                | (data[HeaderSize + 1] << 8)
                                | (data[HeaderSize + 2] << 16)
                                | (data[HeaderSize + 3] << 24));
                            if (rxToken != clientUdpToken) continue;
                        }
                        lastHostUdpRxUtc = now;
                        if (!clientUdpLive)
                        {
                            clientUdpLive = true;
                            fallbackLogged = false;
                            becameLive = true;
                        }
                    }
                    if (becameLive)
                    {
                        LogMsg("Direct UDP voice link established.");
                        RefreshTransportMode();
                    }
                    if (isProbe) continue;
                    Interlocked.Increment(ref packetsReceivedUdp);
                    if (senderId == localPlayerId && !loopbackTest) continue;

                    int len = data.Length - HeaderSize;
                    var opus = new byte[len];
                    if (len > 0) Buffer.BlockCopy(data, HeaderSize, opus, 0, len);
                    PushRemotePacket(senderId, seq, flags, opus);
                }
            }
        }

        void MaintainTransport()
        {
            if (!running) return;
            var now = DateTime.UtcNow;
            if (isHost)
            {
                RefreshTransportMode();
                return;
            }

            UdpClient client;
            IPEndPoint target;
            uint token;
            bool shouldProbe = false;
            bool logFallback = false;
            bool dropped = false;

            lock (udpLock)
            {
                client = udpClient;
                target = hostUdpEndPoint;
                token = clientUdpToken;
                if (client == null || target == null)
                {
                    if (transportMode != (int)VoiceTransportMode.TcpRelay)
                    {
                        transportMode = (int)VoiceTransportMode.TcpRelay;
                        NotifyStatus();
                    }
                    return;
                }

                if (clientUdpLive)
                {
                    if ((now - lastHostUdpRxUtc).TotalSeconds > UdpPeerTimeoutSeconds)
                    {
                        clientUdpLive = false;
                        dropped = true;
                        udpProbeStartedUtc = now;
                    }
                    else if ((now - lastProbeSentUtc).TotalSeconds >= 4.0)
                    {
                        shouldProbe = true;
                        lastProbeSentUtc = now;
                    }
                }
                else
                {
                    double sinceStart = (now - udpProbeStartedUtc).TotalSeconds;
                    double probeInterval = sinceStart < UdpFallbackSeconds ? 0.4 : 10.0;
                    if ((now - lastProbeSentUtc).TotalSeconds >= probeInterval)
                    {
                        shouldProbe = true;
                        lastProbeSentUtc = now;
                    }
                    if (sinceStart >= UdpFallbackSeconds && !fallbackLogged)
                    {
                        fallbackLogged = true;
                        logFallback = true;
                    }
                }
            }

            if (shouldProbe)
            {
                var probe = EncodeProbePacket(localPlayerId, token);
                SendUdpSafe(client, probe, target);
            }
            if (dropped) LogMsg("Direct UDP timed out - falling back to TCP voice relay.");
            else if (logFallback) LogMsg("No UDP response after 2.5s - using TCP voice relay.");
            if (dropped || logFallback) RefreshTransportMode();
        }

        void SendClientProbeNow()
        {
            UdpClient client;
            IPEndPoint target;
            uint token;
            lock (udpLock)
            {
                client = udpClient;
                target = hostUdpEndPoint;
                token = clientUdpToken;
                lastProbeSentUtc = DateTime.UtcNow;
            }
            if (client != null && target != null)
            {
                var probe = EncodeProbePacket(localPlayerId, token);
                SendUdpSafe(client, probe, target);
            }
        }

        static byte[] EncodeProbePacket(int senderId, uint token)
        {
            var tok = new byte[4];
            tok[0] = (byte)(token & 0xFF);
            tok[1] = (byte)((token >> 8) & 0xFF);
            tok[2] = (byte)((token >> 16) & 0xFF);
            tok[3] = (byte)((token >> 24) & 0xFF);
            return EncodePacket(senderId, 0, FlagProbe, tok, 0, 4);
        }

        static IPAddress NormalizeIp(IPAddress ip)
        {
            if (ip == null) return null;
            return ip.IsIPv4MappedToIPv6 ? ip.MapToIPv4() : ip;
        }

        void SendOutboundPacket(byte[] packet)
        {
            if (isHost)
            {
                RelayPacketFromHost(localPlayerId, packet);
                return;
            }

            UdpClient client;
            IPEndPoint target;
            bool useUdp;
            lock (udpLock)
            {
                client = udpClient;
                target = hostUdpEndPoint;
                useUdp = client != null && target != null && clientUdpLive;
            }

            if (useUdp && SendUdpSafe(client, packet, target))
            {
                Interlocked.Increment(ref packetsSentUdp);
            }
            else
            {
                var tcpCb = SendTcpVoice;
                if (tcpCb != null)
                {
                    tcpCb(packet);
                    Interlocked.Increment(ref packetsSentTcp);
                }
            }
        }

        void RelayPacketFromHost(int excludeSenderId, byte[] packet)
        {
            UdpClient client;
            lock (udpLock) client = udpClient;
            var now = DateTime.UtcNow;
            bool anyTcpFallback = false;

            foreach (var kv in peers)
            {
                var peer = kv.Value;
                if (peer.Id == excludeSenderId) continue;

                var ep = peer.UdpEndPoint;
                bool udpLive = client != null && ep != null && (now - peer.LastUdpRxUtc).TotalSeconds < UdpPeerTimeoutSeconds;
                if (udpLive && SendUdpSafe(client, packet, ep))
                {
                    Interlocked.Increment(ref packetsSentUdp);
                }
                else
                {
                    var perPeer = SendTcpVoiceToPeer;
                    if (perPeer != null)
                    {
                        perPeer(peer.Id, packet);
                        Interlocked.Increment(ref packetsSentTcp);
                    }
                    else
                    {
                        anyTcpFallback = true;
                    }
                }
            }

            if (anyTcpFallback && SendTcpVoice != null)
            {
                SendTcpVoice(packet);
                Interlocked.Increment(ref packetsSentTcp);
            }
        }

        static bool SendUdpSafe(UdpClient client, byte[] data, IPEndPoint ep)
        {
            if (client == null || ep == null) return false;
            try
            {
                client.Send(data, data.Length, ep);
                return true;
            }
            catch (Exception) { return false; }
        }

        bool RefreshTransportMode()
        {
            VoiceTransportMode mode;
            if (!enabled)
            {
                mode = VoiceTransportMode.Disabled;
            }
            else if (isHost)
            {
                var now = DateTime.UtcNow;
                int udpPeers = 0, tcpPeers = 0;
                foreach (var kv in peers)
                {
                    var p = kv.Value;
                    if (p.UdpEndPoint != null && (now - p.LastUdpRxUtc).TotalSeconds < UdpPeerTimeoutSeconds) udpPeers++;
                    else tcpPeers++;
                }
                if (udpPeers > 0 && tcpPeers > 0) mode = VoiceTransportMode.Hybrid;
                else if (udpPeers > 0) mode = VoiceTransportMode.UdpDirect;
                else if (tcpPeers > 0) mode = VoiceTransportMode.TcpRelay;
                else mode = localUdpPort > 0 ? VoiceTransportMode.UdpDirect : VoiceTransportMode.TcpRelay;
            }
            else
            {
                lock (udpLock)
                {
                    if (clientUdpLive) mode = VoiceTransportMode.UdpDirect;
                    else if (udpClient != null && hostUdpEndPoint != null && (DateTime.UtcNow - udpProbeStartedUtc).TotalSeconds < UdpFallbackSeconds)
                        mode = VoiceTransportMode.Probing;
                    else
                        mode = VoiceTransportMode.TcpRelay;
                }
            }

            if (Interlocked.Exchange(ref transportMode, (int)mode) != (int)mode)
            {
                NotifyStatus();
                return true;
            }
            return false;
        }

        // ---- Audio Capture Thread (winmm waveIn + OpusEncoder) ----
        void CaptureLoop(ManualResetEvent runStop)
        {
            OpusEncoder encoder = null;
            int appliedBitrate = 0;
            var pcm = new short[FrameSamples];
            var opusOut = new byte[MaxPacketBytes - HeaderSize];
            bool loggedMissing = false;

            while (running && !IsSignaled(runStop))
            {
                uint numDevs = 0;
                try { numDevs = WinMm.waveInGetNumDevs(); } catch (Exception) { }
                if (numDevs == 0)
                {
                    activeInputName = "None";
                    if (!loggedMissing)
                    {
                        loggedMissing = true;
                        LogMsg("No microphone detected - voice playback still active (listen-only).");
                        NotifyStatus();
                    }
                    if (WaitStop(runStop, DeviceRetryDelayMs)) break;
                    continue;
                }

                uint devId = ResolveDeviceId(inputDeviceIndex, numDevs);
                activeInputName = GetDeviceLabel(true, devId);
                IntPtr hwi = IntPtr.Zero;
                WaveBuffer[] buffers = null;

                using (var waveEv = new AutoResetEvent(false))
                {
                    var fmt = BuildWaveFormat(channels: 1);
                    uint rc = WinMm.waveInOpen(out hwi, devId, ref fmt, waveEv.SafeWaitHandle.DangerousGetHandle(), IntPtr.Zero, WinMm.CALLBACK_EVENT);
                    if (rc != 0 || hwi == IntPtr.Zero)
                    {
                        if (!loggedMissing)
                        {
                            loggedMissing = true;
                            LogMsg($"Could not open microphone ({activeInputName}, WinMM err {rc}) - retrying in background.");
                            NotifyStatus();
                        }
                        if (WaitStop(runStop, DeviceRetryDelayMs)) break;
                        continue;
                    }

                    loggedMissing = false;
                    NotifyStatus();

                    try
                    {
                        if (encoder == null)
                        {
                            encoder = new OpusEncoder(SampleRate, 1, OpusApplication.OPUS_APPLICATION_VOIP)
                            {
                                SignalType = OpusSignal.OPUS_SIGNAL_VOICE,
                                UseInbandFEC = true,
                                PacketLossPercent = 12,
                                UseDTX = true,
                                Complexity = 5,
                            };
                            appliedBitrate = bitrate;
                            encoder.Bitrate = appliedBitrate;
                        }

                        buffers = new WaveBuffer[CaptureBufferCount];
                        for (int i = 0; i < CaptureBufferCount; i++)
                        {
                            buffers[i] = new WaveBuffer(MonoFrameBytes);
                            if (WinMm.waveInPrepareHeader(hwi, buffers[i].HdrPtr, WaveBuffer.HeaderByteSize) != 0)
                                throw new InvalidOperationException("waveInPrepareHeader failed");
                            buffers[i].Prepared = true;
                            if (WinMm.waveInAddBuffer(hwi, buffers[i].HdrPtr, WaveBuffer.HeaderByteSize) != 0)
                                throw new InvalidOperationException("waveInAddBuffer failed");
                        }

                        if (WinMm.waveInStart(hwi) != 0)
                            throw new InvalidOperationException("waveInStart failed");

                        int vadHoldFrames = 0;
                        int pttHoldFrames = 0;
                        bool wasSending = false;
                        int cursor = 0;
                        long lastDoneTick = Stopwatch.GetTimestamp();
                        long stallLimitTicks = Stopwatch.Frequency * 2;
                        var waits = new WaitHandle[] { runStop, waveEv };

                        while (running && !IsSignaled(runStop))
                        {
                            int w = WaitHandle.WaitAny(waits, 50);
                            if (w == 0 || !running || IsSignaled(runStop)) break;

                            bool progressed = false;
                            for (int n = 0; n < CaptureBufferCount && running && !IsSignaled(runStop); n++)
                            {
                                var wb = buffers[cursor];
                                if (!wb.IsDone()) break;
                                progressed = true;
                                lastDoneTick = Stopwatch.GetTimestamp();
                                cursor = (cursor + 1) % CaptureBufferCount;
                                uint recorded = wb.BytesRecorded();
                                if (recorded >= MonoFrameBytes)
                                {
                                    ProcessCapturedFrame(wb.Data, pcm, encoder, ref appliedBitrate, opusOut,
                                        ref vadHoldFrames, ref pttHoldFrames, ref wasSending);
                                }

                                wb.ClearDoneFlag();
                                uint addRc = WinMm.waveInAddBuffer(hwi, wb.HdrPtr, WaveBuffer.HeaderByteSize);
                                if (addRc != 0)
                                    throw new InvalidOperationException("Microphone disconnected (waveInAddBuffer=" + addRc + ")");
                            }

                            if (!progressed && running && !IsSignaled(runStop) && (Stopwatch.GetTimestamp() - lastDoneTick) > stallLimitTicks)
                                throw new InvalidOperationException("Audio device stalled");
                        }
                    }
                    catch (Exception ex)
                    {
                        if (running && !IsSignaled(runStop)) LogMsg("Microphone stream interrupted: " + ex.Message);
                    }
                    finally
                    {
                        try { WinMm.waveInStop(hwi); } catch (Exception) { }
                        try { WinMm.waveInReset(hwi); } catch (Exception) { }
                        if (buffers != null)
                        {
                            foreach (var wb in buffers)
                            {
                                if (wb == null) continue;
                                if (wb.Prepared)
                                {
                                    try { WinMm.waveInUnprepareHeader(hwi, wb.HdrPtr, WaveBuffer.HeaderByteSize); } catch (Exception) { }
                                }
                                wb.Dispose();
                            }
                        }
                        try { WinMm.waveInClose(hwi); } catch (Exception) { }
                        SetLocalSpeaking(false);
                    }
                }

                if (running && WaitStop(runStop, DeviceRetryDelayMs)) break;
            }
        }

        void ProcessCapturedFrame(
            byte[] rawBytes, short[] pcm, OpusEncoder encoder, ref int appliedBitrate, byte[] opusOut,
            ref int vadHoldFrames, ref int pttHoldFrames, ref bool wasSending)
        {
            Buffer.BlockCopy(rawBytes, 0, pcm, 0, MonoFrameBytes);

            float gain = micGain;
            double sumSq = 0;
            for (int i = 0; i < FrameSamples; i++)
            {
                float s = pcm[i] * gain;
                if (s > 32767f) s = 32767f;
                else if (s < -32768f) s = -32768f;
                short clamped = (short)s;
                pcm[i] = clamped;
                double norm = clamped * (1.0 / 32768.0);
                sumSq += norm * norm;
            }

            float rms = (float)Math.Sqrt(sumSq / FrameSamples);
            float meter = muted ? 0f : Clamp((float)Math.Pow(rms * 4.0, 0.6), 0f, 1f);
            if (Math.Abs(meter - lastMicLevel) > 0.01f || (meter == 0f && lastMicLevel != 0f))
            {
                lastMicLevel = meter;
                LevelChanged?.Invoke(meter);
            }

            bool wantTransmit = false;
            if (!muted)
            {
                if (pushToTalk)
                {
                    bool pttDown = manualPttDown || (pttVirtualKey > 0 && (WinMm.GetAsyncKeyState(pttVirtualKey) & 0x8000) != 0);
                    if (pttDown) pttHoldFrames = 6; // 120 ms tail
                    if (pttHoldFrames > 0)
                    {
                        wantTransmit = true;
                        if (!pttDown) pttHoldFrames--;
                    }
                }
                else
                {
                    if (rms >= vadThreshold) vadHoldFrames = 15; // 300 ms syllable hang-time
                    if (vadHoldFrames > 0)
                    {
                        wantTransmit = true;
                        vadHoldFrames--;
                    }
                }
            }
            else
            {
                vadHoldFrames = 0;
                pttHoldFrames = 0;
            }

            if (!wantTransmit)
            {
                if (wasSending)
                {
                    wasSending = false;
                    SetLocalSpeaking(false);
                    // Send tiny end-of-talkspurt frame so remote jitter buffers cleanly stop without PLC tail
                    ushort endSeq = (ushort)Interlocked.Increment(ref txSeq);
                    byte endFlags = (byte)(FlagEndOfTalk | (radioMode || !positional ? FlagRadio : 0));
                    var endPkt = EncodePacket(localPlayerId, endSeq, endFlags, null, 0, 0);
                    SendOutboundPacket(endPkt);
                    if (loopbackTest) PushRemotePacket(0, endSeq, endFlags, Array.Empty<byte>());
                }
                return;
            }

            int desiredBr = bitrate;
            if (desiredBr != appliedBitrate)
            {
                encoder.Bitrate = desiredBr;
                appliedBitrate = desiredBr;
            }

            int encodedLen = encoder.Encode(pcm, 0, FrameSamples, opusOut, 0, opusOut.Length);
            if (encodedLen <= 0) return;

            // Opus DTX returns 1-byte TOC packet on silence: skip sending while PTT held silently
            if (encodedLen <= 2)
            {
                if (wasSending)
                {
                    wasSending = false;
                    SetLocalSpeaking(false);
                }
                return;
            }

            if (!wasSending)
            {
                wasSending = true;
                SetLocalSpeaking(true);
            }

            ushort seq = (ushort)Interlocked.Increment(ref txSeq);
            byte flags = (radioMode || !positional) ? FlagRadio : (byte)0;
            var pkt = EncodePacket(localPlayerId, seq, flags, opusOut, 0, encodedLen);
            SendOutboundPacket(pkt);

            if (loopbackTest)
            {
                var copy = new byte[encodedLen];
                Buffer.BlockCopy(opusOut, 0, copy, 0, encodedLen);
                PushRemotePacket(0, seq, (byte)(flags | FlagRadio), copy);
            }
        }

        // ---- Audio Playback & 3D Spatial Mixer Thread (winmm waveOut + OpusDecoder) ----
        void PlaybackLoop(ManualResetEvent runStop)
        {
            var mixBuf = new float[FrameSamples * 2];
            var decodedMono = new short[FrameSamples];
            bool loggedMissing = false;
            var swMaint = Stopwatch.StartNew();

            while (running && !IsSignaled(runStop))
            {
                uint numDevs = 0;
                try { numDevs = WinMm.waveOutGetNumDevs(); } catch (Exception) { }
                if (numDevs == 0)
                {
                    activeOutputName = "None";
                    if (!loggedMissing)
                    {
                        loggedMissing = true;
                        LogMsg("No audio output device detected - retrying in background.");
                        NotifyStatus();
                    }
                    MaintainTransport();
                    if (WaitStop(runStop, DeviceRetryDelayMs)) break;
                    continue;
                }

                uint devId = ResolveDeviceId(outputDeviceIndex, numDevs);
                activeOutputName = GetDeviceLabel(false, devId);
                IntPtr hwo = IntPtr.Zero;
                WaveBuffer[] buffers = null;

                using (var waveEv = new AutoResetEvent(false))
                {
                    var fmt = BuildWaveFormat(channels: 2);
                    uint rc = WinMm.waveOutOpen(out hwo, devId, ref fmt, waveEv.SafeWaitHandle.DangerousGetHandle(), IntPtr.Zero, WinMm.CALLBACK_EVENT);
                    if (rc != 0 || hwo == IntPtr.Zero)
                    {
                        if (!loggedMissing)
                        {
                            loggedMissing = true;
                            LogMsg($"Could not open audio output ({activeOutputName}, WinMM err {rc}) - retrying in background.");
                            NotifyStatus();
                        }
                        MaintainTransport();
                        if (WaitStop(runStop, DeviceRetryDelayMs)) break;
                        continue;
                    }

                    loggedMissing = false;
                    NotifyStatus();

                    try
                    {
                        buffers = new WaveBuffer[PlayBufferCount];
                        for (int i = 0; i < PlayBufferCount; i++)
                        {
                            buffers[i] = new WaveBuffer(StereoFrameBytes);
                            if (WinMm.waveOutPrepareHeader(hwo, buffers[i].HdrPtr, WaveBuffer.HeaderByteSize) != 0)
                                throw new InvalidOperationException("waveOutPrepareHeader failed");
                            buffers[i].Prepared = true;
                            // Prime ring with silent buffers so waveOut clock ticks smoothly every 20 ms
                            if (WinMm.waveOutWrite(hwo, buffers[i].HdrPtr, WaveBuffer.HeaderByteSize) != 0)
                                throw new InvalidOperationException("waveOutWrite prime failed");
                        }

                        var waits = new WaitHandle[] { runStop, waveEv };
                        int cursor = 0;
                        long lastDoneTick = Stopwatch.GetTimestamp();
                        long stallLimitTicks = Stopwatch.Frequency * 2;

                        while (running && !IsSignaled(runStop))
                        {
                            int w = WaitHandle.WaitAny(waits, 30);
                            if (w == 0 || !running || IsSignaled(runStop)) break;

                            if (swMaint.ElapsedMilliseconds >= 250)
                            {
                                swMaint.Restart();
                                MaintainTransport();
                            }

                            bool progressed = false;
                            for (int n = 0; n < PlayBufferCount && running && !IsSignaled(runStop); n++)
                            {
                                var wb = buffers[cursor];
                                if (!wb.IsDone()) break;
                                progressed = true;
                                lastDoneTick = Stopwatch.GetTimestamp();
                                cursor = (cursor + 1) % PlayBufferCount;

                                MixFrame(mixBuf, decodedMono, wb.Data);
                                wb.ClearDoneFlag();
                                uint wrc = WinMm.waveOutWrite(hwo, wb.HdrPtr, WaveBuffer.HeaderByteSize);
                                if (wrc != 0)
                                    throw new InvalidOperationException("Audio output disconnected (waveOutWrite=" + wrc + ")");
                            }

                            if (!progressed && running && !IsSignaled(runStop) && (Stopwatch.GetTimestamp() - lastDoneTick) > stallLimitTicks)
                                throw new InvalidOperationException("Audio device stalled");
                        }
                    }
                    catch (Exception ex)
                    {
                        if (running && !IsSignaled(runStop)) LogMsg("Audio output stream interrupted: " + ex.Message);
                    }
                    finally
                    {
                        try { WinMm.waveOutReset(hwo); } catch (Exception) { }
                        if (buffers != null)
                        {
                            foreach (var wb in buffers)
                            {
                                if (wb == null) continue;
                                if (wb.Prepared)
                                {
                                    try { WinMm.waveOutUnprepareHeader(hwo, wb.HdrPtr, WaveBuffer.HeaderByteSize); } catch (Exception) { }
                                }
                                wb.Dispose();
                            }
                        }
                        try { WinMm.waveOutClose(hwo); } catch (Exception) { }
                    }
                }

                if (running && WaitStop(runStop, DeviceRetryDelayMs)) break;
            }
        }

        void MixFrame(float[] mixBuf, short[] decodedMono, byte[] outStereoBytes)
        {
            Array.Clear(mixBuf, 0, mixBuf.Length);

            // Snapshot listener pose once per 20 ms frame
            string lMap;
            double lx, ly, lz, lYaw;
            bool lInLevel;
            DateTime lUpdated;
            lock (localPoseLock)
            {
                lMap = localPose.Map;
                lx = localPose.X;
                ly = localPose.Y;
                lz = localPose.Z;
                lYaw = localPose.Yaw;
                lInLevel = localPose.InLevel;
                lUpdated = localPose.UpdatedUtc;
            }

            // Source 2 right unit vector from yaw: forward = (cos(y), sin(y), 0), right = (sin(y), -cos(y), 0)
            double yawRad = lYaw * (Math.PI / 180.0);
            double rightX = Math.Sin(yawRad);
            double rightY = -Math.Cos(yawRad);

            var now = DateTime.UtcNow;
            bool anyAudio = false;
            bool usePositional = positional && !radioMode;

            foreach (var kv in speakers)
            {
                var stream = kv.Value;
                bool wasSpeaking = stream.IsSpeaking;
                bool gotAudio = stream.DecodeNextFrame(decodedMono, now, out byte frameFlags, out bool lostPacket);
                if (lostPacket) Interlocked.Increment(ref packetsLost);

                bool nowSpeaking = stream.IsSpeaking;
                if (wasSpeaking != nowSpeaking) SpeakingChanged?.Invoke(stream.PeerId, nowSpeaking);
                if (!gotAudio) continue;

                ComputeSpatialGains(
                    stream.PeerId, frameFlags, usePositional,
                    lMap, lx, ly, lz, rightX, rightY, lInLevel, lUpdated, now,
                    out float targetL, out float targetR);

                float curL = stream.PrevGainL;
                float curR = stream.PrevGainR;
                stream.PrevGainL = targetL;
                stream.PrevGainR = targetR;

                if (curL < 0.0001f && curR < 0.0001f && targetL < 0.0001f && targetR < 0.0001f)
                    continue;

                anyAudio = true;
                float stepL = (targetL - curL) * (1f / FrameSamples);
                float stepR = (targetR - curR) * (1f / FrameSamples);
                const float invScale = 1f / 32768f;

                for (int i = 0; i < FrameSamples; i++)
                {
                    float s = decodedMono[i] * invScale;
                    mixBuf[i * 2] += s * curL;
                    mixBuf[i * 2 + 1] += s * curR;
                    curL += stepL;
                    curR += stepR;
                }
            }

            if (!anyAudio)
            {
                Array.Clear(outStereoBytes, 0, outStereoBytes.Length);
                return;
            }

            float master = outputVolume;
            for (int i = 0; i < FrameSamples * 2; i++)
            {
                float v = SoftLimit(mixBuf[i] * master);
                int sample = (int)Math.Round(v * 32767f);
                if (sample > 32767) sample = 32767;
                else if (sample < -32768) sample = -32768;
                outStereoBytes[i * 2] = (byte)(sample & 0xFF);
                outStereoBytes[i * 2 + 1] = (byte)((sample >> 8) & 0xFF);
            }
        }

        void ComputeSpatialGains(
            int peerId, byte frameFlags, bool usePositional,
            string lMap, double lx, double ly, double lz, double rightX, double rightY, bool lInLevel, DateTime lUpdated, DateTime now,
            out float gainL, out float gainR)
        {
            const float centerGain = 0.70710678f; // equal-power center

            // Non-positional / radio / loopback / lobby fallback -> crisp centered audio
            if (!usePositional || (frameFlags & FlagRadio) != 0 || peerId == 0)
            {
                gainL = centerGain;
                gainR = centerGain;
                return;
            }

            if (!lInLevel || (now - lUpdated).TotalSeconds > 5.0 || !remotePoses.TryGetValue(peerId, out var rp))
            {
                gainL = centerGain;
                gainR = centerGain;
                return;
            }

            string rMap;
            double rx, ry, rz;
            bool rInLevel;
            DateTime rUpdated;
            lock (rp)
            {
                rMap = rp.Map;
                rx = rp.X;
                ry = rp.Y;
                rz = rp.Z;
                rInLevel = rp.InLevel;
                rUpdated = rp.UpdatedUtc;
            }

            if (!rInLevel || (now - rUpdated).TotalSeconds > 5.0)
            {
                gainL = centerGain;
                gainR = centerGain;
                return;
            }

            // Same-map isolation during gameplay
            if (!string.IsNullOrEmpty(lMap) && !string.IsNullOrEmpty(rMap) &&
                !string.Equals(lMap, rMap, StringComparison.OrdinalIgnoreCase))
            {
                gainL = 0f;
                gainR = 0f;
                return;
            }

            double dx = rx - lx;
            double dy = ry - ly;
            double dz = rz - lz;
            double dist = Math.Sqrt(dx * dx + dy * dy + dz * dz);

            double atten = ComputeDistanceAttenuation(dist);
            if (atten <= 0.0)
            {
                gainL = 0f;
                gainR = 0f;
                return;
            }

            double horizDist = Math.Sqrt(dx * dx + dy * dy);
            double pan = 0.0;
            if (horizDist > 1e-3)
            {
                double dot = (dx * rightX + dy * rightY) / horizDist;
                // Smoothly center when teammate stands right on top of you (< 48 units)
                double panBlend = Math.Min(1.0, horizDist / 48.0);
                // Cap effective pan at 0.88 so headphones retain subtle cross-ear natural bleed
                pan = Math.Max(-1.0, Math.Min(1.0, dot * panBlend)) * 0.88;
            }

            // Equal-power stereo panning
            double theta = (pan + 1.0) * (Math.PI * 0.25);
            gainL = (float)(Math.Cos(theta) * atten);
            gainR = (float)(Math.Sin(theta) * atten);
        }

        /// <summary>
        /// Smooth inverse-distance rolloff: full gain inside 140 units (~3.5m),
        /// soft knee through mid-range, smoothly reaching 0 at 1600 units (~40m).
        /// </summary>
        public static double ComputeDistanceAttenuation(double distance)
        {
            if (distance <= FullGainDistance) return 1.0;
            if (distance >= MaxAudibleDistance) return 0.0;
            double excess = distance - FullGainDistance;
            double inv = FullGainDistance / (FullGainDistance + excess * 0.75);
            double t = excess / (MaxAudibleDistance - FullGainDistance);
            double window = 1.0 - t * t; // smooth fade to exact 0 at MaxAudibleDistance
            return inv * window;
        }

        static float SoftLimit(float x)
        {
            float ax = Math.Abs(x);
            if (ax <= 0.85f) return x;
            // Smooth saturation knee mapping [0.85, +inf) -> [0.85, 1.0)
            float excess = ax - 0.85f;
            float limited = 0.85f + 0.15f * (excess / (excess + 0.15f));
            return x < 0f ? -limited : limited;
        }

        // ---- Small helpers ----
        void SetLocalSpeaking(bool speaking)
        {
            if (localSpeaking == speaking) return;
            localSpeaking = speaking;
            SpeakingChanged?.Invoke(localPlayerId, speaking);
        }

        bool WaitStop(ManualResetEvent ev, int ms)
        {
            if (ev == null || !running) return true;
            try { return ev.WaitOne(ms); } catch (Exception) { return true; }
        }

        static bool IsSignaled(ManualResetEvent ev)
        {
            if (ev == null) return true;
            try { return ev.WaitOne(0); } catch (Exception) { return true; }
        }

        static uint ResolveDeviceId(int index, uint numDevs) =>
            index >= 0 && (uint)index < numDevs ? (uint)index : WinMm.WAVE_MAPPER;

        static string GetDeviceLabel(bool input, uint devId)
        {
            if (devId == WinMm.WAVE_MAPPER) return "System Default";
            var list = input ? GetInputDevices() : GetOutputDevices();
            return devId < list.Count ? list[(int)devId] : "#" + devId;
        }

        static WinMm.WAVEFORMATEX BuildWaveFormat(ushort channels)
        {
            ushort blockAlign = (ushort)(channels * 2);
            return new WinMm.WAVEFORMATEX
            {
                wFormatTag = 1, // WAVE_FORMAT_PCM
                nChannels = channels,
                nSamplesPerSec = SampleRate,
                wBitsPerSample = 16,
                nBlockAlign = blockAlign,
                nAvgBytesPerSec = (uint)(SampleRate * blockAlign),
                cbSize = 0,
            };
        }

        static float Clamp(float v, float lo, float hi) => v < lo ? lo : (v > hi ? hi : v);

        static bool JoinQuiet(Thread t, int ms)
        {
            if (t == null || t == Thread.CurrentThread) return true;
            try { return t.Join(ms); } catch (Exception) { return true; }
        }

        void LogMsg(string text) => Log?.Invoke("[VOICE] " + text);
        void NotifyStatus() => StatusChanged?.Invoke();

        public void Dispose()
        {
            var ev = new LifecycleEvents();
            lock (lifecycleLock)
            {
                if (disposed) return;
                disposed = true;
                enabled = false;
                StopEngineLocked(ev);
            }
            FlushLifecycleEvents(ev);
        }

        // ---- Nested types ----
        sealed class LifecycleEvents
        {
            public int BoundUdpPort;
            public bool LevelZero;
            public List<int> StoppedSpeaking;
            public bool RefreshTransport;
            public bool NotifyStatus;

            public void AddStoppedSpeaker(int id)
            {
                if (StoppedSpeaking == null) StoppedSpeaking = new List<int>();
                StoppedSpeaking.Add(id);
            }
        }

        sealed class PeerNet
        {
            public int Id;
            public IPAddress ExpectedIp;
            public uint UdpToken;
            public volatile bool UdpAuthenticated;
            public volatile IPEndPoint UdpEndPoint;
            public DateTime LastUdpRxUtc;
        }

        sealed class PoseState
        {
            public string Map;
            public double X, Y, Z, Yaw;
            public bool InLevel;
            public DateTime UpdatedUtc;
        }

        struct JitterSlot
        {
            public bool Valid;
            public ushort Seq;
            public byte Flags;
            public byte[] Data;
            public int Len;
        }

        /// <summary>Per-remote-speaker reorder/jitter buffer + Opus decoder with FEC & PLC.</summary>
        sealed class SpeakerStream
        {
            public readonly int PeerId;
            public float PrevGainL = 0.70710678f;
            public float PrevGainR = 0.70710678f;
            public volatile bool IsSpeaking;

            readonly object gate = new object();
            readonly JitterSlot[] slots = new JitterSlot[JitterSlots];
            readonly OpusDecoder decoder = new OpusDecoder(SampleRate, 1);

            bool primed;
            bool ending;
            volatile bool needsReset;
            ushort expectedSeq;
            ushort minQueuedSeq;
            int queuedCount;
            int consecutiveLost;
            byte lastFlags;
            DateTime firstQueuedUtc;
            DateTime lastRxUtc = DateTime.MinValue;

            public SpeakerStream(int peerId) { PeerId = peerId; }

            public void Reset()
            {
                lock (gate)
                {
                    ClearSlotsLocked();
                    primed = false;
                    ending = false;
                    consecutiveLost = 0;
                    IsSpeaking = false;
                    needsReset = true;
                }
            }

            public void Enqueue(ushort seq, byte flags, byte[] opus)
            {
                var now = DateTime.UtcNow;
                lock (gate)
                {
                    bool gapReset = lastRxUtc != DateTime.MinValue && (now - lastRxUtc).TotalMilliseconds > JitterResetGapMs;
                    if (gapReset || (primed && Math.Abs(SeqDiff(seq, expectedSeq)) >= JitterSlots))
                    {
                        ClearSlotsLocked();
                        primed = false;
                        ending = false;
                        consecutiveLost = 0;
                        if (gapReset) needsReset = true;
                    }

                    lastRxUtc = now;

                    // Drop very late packets that already played
                    if (primed && SeqDiff(seq, expectedSeq) < 0) return;

                    int idx = seq & (JitterSlots - 1);
                    if (!slots[idx].Valid)
                    {
                        if (queuedCount == 0)
                        {
                            minQueuedSeq = seq;
                            firstQueuedUtc = now;
                        }
                        else if (!primed && SeqDiff(seq, minQueuedSeq) < 0)
                        {
                            minQueuedSeq = seq;
                        }
                        queuedCount++;
                    }

                    slots[idx].Valid = true;
                    slots[idx].Seq = seq;
                    slots[idx].Flags = flags;
                    slots[idx].Data = opus;
                    slots[idx].Len = opus.Length;
                    if ((flags & FlagEndOfTalk) == 0 && opus.Length > 0) ending = false;

                    if (!primed && queuedCount >= JitterTargetFrames)
                    {
                        expectedSeq = minQueuedSeq;
                        primed = true;
                    }
                }
            }

            public bool DecodeNextFrame(short[] pcmOut, DateTime now, out byte frameFlags, out bool lostPacket)
            {
                frameFlags = lastFlags;
                lostPacket = false;

                byte[] packetData = null;
                int packetLen = 0;
                bool useFec = false;
                bool doPlc = false;
                bool doReset = false;

                lock (gate)
                {
                    if (!primed)
                    {
                        if (queuedCount > 0 && (now - firstQueuedUtc).TotalMilliseconds >= 35)
                        {
                            expectedSeq = minQueuedSeq;
                            primed = true;
                        }
                        else
                        {
                            IsSpeaking = false;
                            return false;
                        }
                    }

                    // If stream fell behind by > 6 frames (burst arrival), skip ahead to keep latency tight
                    while (queuedCount > 6)
                    {
                        int dropIdx = expectedSeq & (JitterSlots - 1);
                        if (slots[dropIdx].Valid && slots[dropIdx].Seq == expectedSeq)
                        {
                            slots[dropIdx].Valid = false;
                            queuedCount--;
                        }
                        expectedSeq++;
                    }

                    int idx = expectedSeq & (JitterSlots - 1);
                    if (slots[idx].Valid && slots[idx].Seq == expectedSeq)
                    {
                        packetData = slots[idx].Data;
                        packetLen = slots[idx].Len;
                        frameFlags = slots[idx].Flags;
                        lastFlags = frameFlags;
                        slots[idx].Valid = false;
                        queuedCount = Math.Max(0, queuedCount - 1);
                        expectedSeq++;
                        consecutiveLost = 0;

                        if ((frameFlags & FlagEndOfTalk) != 0 && packetLen == 0)
                        {
                            ending = true;
                            if (queuedCount == 0)
                            {
                                primed = false;
                                ending = false;
                                IsSpeaking = false;
                            }
                            return false;
                        }
                        if ((frameFlags & FlagEndOfTalk) != 0) ending = true;
                    }
                    else
                    {
                        // Missing expectedSeq: try in-band FEC from expectedSeq+1 first
                        ushort nextSeq = (ushort)(expectedSeq + 1);
                        int nextIdx = nextSeq & (JitterSlots - 1);
                        if (!ending && consecutiveLost < 3 && slots[nextIdx].Valid && slots[nextIdx].Seq == nextSeq && slots[nextIdx].Len > 0)
                        {
                            packetData = slots[nextIdx].Data;
                            packetLen = slots[nextIdx].Len;
                            frameFlags = slots[nextIdx].Flags;
                            lastFlags = frameFlags;
                            useFec = true;
                            lostPacket = true;
                            expectedSeq++;
                            consecutiveLost++;
                        }
                        else if (!ending && consecutiveLost < MaxPlcFrames && (now - lastRxUtc).TotalMilliseconds < JitterResetGapMs)
                        {
                            doPlc = true;
                            lostPacket = true;
                            expectedSeq++;
                            consecutiveLost++;
                        }
                        else
                        {
                            primed = false;
                            ending = false;
                            consecutiveLost = 0;
                            IsSpeaking = false;
                            return false;
                        }
                    }

                    if (needsReset)
                    {
                        needsReset = false;
                        doReset = true;
                    }
                }

                try
                {
                    if (doReset) decoder.ResetState();
                    int decoded;
                    if (doPlc)
                        decoded = decoder.Decode(null, 0, 0, pcmOut, 0, FrameSamples, false);
                    else if (useFec)
                        decoded = decoder.Decode(packetData, 0, packetLen, pcmOut, 0, FrameSamples, true);
                    else
                        decoded = decoder.Decode(packetData, 0, packetLen, pcmOut, 0, FrameSamples, false);

                    if (decoded < FrameSamples)
                        Array.Clear(pcmOut, Math.Max(0, decoded), FrameSamples - Math.Max(0, decoded));

                    IsSpeaking = true;
                    return decoded > 0;
                }
                catch (Exception)
                {
                    decoder.ResetState();
                    Array.Clear(pcmOut, 0, FrameSamples);
                    return false;
                }
            }

            void ClearSlotsLocked()
            {
                for (int i = 0; i < JitterSlots; i++)
                {
                    slots[i].Valid = false;
                    slots[i].Data = null;
                    slots[i].Len = 0;
                }
                queuedCount = 0;
            }

            static int SeqDiff(ushort a, ushort b) => (short)(a - b);
        }

        /// <summary>Pinned audio PCM buffer + unmanaged WAVEHDR struct for leak-free WinMM I/O.</summary>
        sealed class WaveBuffer : IDisposable
        {
            public static readonly uint HeaderByteSize = (uint)Marshal.SizeOf(typeof(WinMm.WAVEHDR));
            static readonly int FlagsOffset = Marshal.OffsetOf(typeof(WinMm.WAVEHDR), "dwFlags").ToInt32();
            static readonly int BytesRecordedOffset = Marshal.OffsetOf(typeof(WinMm.WAVEHDR), "dwBytesRecorded").ToInt32();

            public readonly byte[] Data;
            public readonly IntPtr HdrPtr;
            public bool Prepared;

            GCHandle dataPin;
            bool disposed;

            public WaveBuffer(int byteLength)
            {
                Data = new byte[byteLength];
                dataPin = GCHandle.Alloc(Data, GCHandleType.Pinned);
                HdrPtr = Marshal.AllocHGlobal((int)HeaderByteSize);
                var hdr = new WinMm.WAVEHDR
                {
                    lpData = dataPin.AddrOfPinnedObject(),
                    dwBufferLength = (uint)byteLength,
                };
                Marshal.StructureToPtr(hdr, HdrPtr, false);
            }

            public bool IsDone()
            {
                Thread.MemoryBarrier();
                uint flags = (uint)Marshal.ReadInt32(HdrPtr, FlagsOffset);
                return (flags & WinMm.WHDR_DONE) != 0;
            }

            public uint BytesRecorded()
            {
                Thread.MemoryBarrier();
                return (uint)Marshal.ReadInt32(HdrPtr, BytesRecordedOffset);
            }

            public void ClearDoneFlag()
            {
                uint flags = (uint)Marshal.ReadInt32(HdrPtr, FlagsOffset);
                Marshal.WriteInt32(HdrPtr, FlagsOffset, (int)(flags & ~WinMm.WHDR_DONE));
                Marshal.WriteInt32(HdrPtr, BytesRecordedOffset, 0);
                Thread.MemoryBarrier();
            }

            public void Dispose()
            {
                if (disposed) return;
                disposed = true;
                if (HdrPtr != IntPtr.Zero) Marshal.FreeHGlobal(HdrPtr);
                if (dataPin.IsAllocated) dataPin.Free();
            }
        }

        static class WinMm
        {
            public const uint WAVE_MAPPER = 0xFFFFFFFF;
            public const uint CALLBACK_EVENT = 0x00050000;
            public const uint WHDR_DONE = 0x00000001;

            [StructLayout(LayoutKind.Sequential, Pack = 1)]
            public struct WAVEFORMATEX
            {
                public ushort wFormatTag;
                public ushort nChannels;
                public uint nSamplesPerSec;
                public uint nAvgBytesPerSec;
                public ushort nBlockAlign;
                public ushort wBitsPerSample;
                public ushort cbSize;
            }

            [StructLayout(LayoutKind.Sequential)]
            public struct WAVEHDR
            {
                public IntPtr lpData;
                public uint dwBufferLength;
                public uint dwBytesRecorded;
                public IntPtr dwUser;
                public uint dwFlags;
                public uint dwLoops;
                public IntPtr lpNext;
                public IntPtr reserved;
            }

            [StructLayout(LayoutKind.Sequential, Pack = 1, CharSet = CharSet.Unicode)]
            public struct WAVEINCAPSW
            {
                public ushort wMid;
                public ushort wPid;
                public uint vDriverVersion;
                [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
                public string szPname;
                public uint dwFormats;
                public ushort wChannels;
                public ushort wReserved1;
            }

            [StructLayout(LayoutKind.Sequential, Pack = 1, CharSet = CharSet.Unicode)]
            public struct WAVEOUTCAPSW
            {
                public ushort wMid;
                public ushort wPid;
                public uint vDriverVersion;
                [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)]
                public string szPname;
                public uint dwFormats;
                public ushort wChannels;
                public ushort wReserved1;
                public uint dwSupport;
            }

            [DllImport("winmm.dll")] public static extern uint waveInGetNumDevs();
            [DllImport("winmm.dll", CharSet = CharSet.Unicode)] public static extern uint waveInGetDevCapsW(UIntPtr uDeviceID, ref WAVEINCAPSW pwic, uint cbwic);
            [DllImport("winmm.dll")] public static extern uint waveInOpen(out IntPtr phwi, uint uDeviceID, ref WAVEFORMATEX pwfx, IntPtr dwCallback, IntPtr dwInstance, uint fdwOpen);
            [DllImport("winmm.dll")] public static extern uint waveInPrepareHeader(IntPtr hwi, IntPtr pwh, uint cbwh);
            [DllImport("winmm.dll")] public static extern uint waveInAddBuffer(IntPtr hwi, IntPtr pwh, uint cbwh);
            [DllImport("winmm.dll")] public static extern uint waveInStart(IntPtr hwi);
            [DllImport("winmm.dll")] public static extern uint waveInStop(IntPtr hwi);
            [DllImport("winmm.dll")] public static extern uint waveInReset(IntPtr hwi);
            [DllImport("winmm.dll")] public static extern uint waveInUnprepareHeader(IntPtr hwi, IntPtr pwh, uint cbwh);
            [DllImport("winmm.dll")] public static extern uint waveInClose(IntPtr hwi);

            [DllImport("winmm.dll")] public static extern uint waveOutGetNumDevs();
            [DllImport("winmm.dll", CharSet = CharSet.Unicode)] public static extern uint waveOutGetDevCapsW(UIntPtr uDeviceID, ref WAVEOUTCAPSW pwoc, uint cbwoc);
            [DllImport("winmm.dll")] public static extern uint waveOutOpen(out IntPtr phwo, uint uDeviceID, ref WAVEFORMATEX pwfx, IntPtr dwCallback, IntPtr dwInstance, uint fdwOpen);
            [DllImport("winmm.dll")] public static extern uint waveOutPrepareHeader(IntPtr hwo, IntPtr pwh, uint cbwh);
            [DllImport("winmm.dll")] public static extern uint waveOutWrite(IntPtr hwo, IntPtr pwh, uint cbwh);
            [DllImport("winmm.dll")] public static extern uint waveOutReset(IntPtr hwo);
            [DllImport("winmm.dll")] public static extern uint waveOutUnprepareHeader(IntPtr hwo, IntPtr pwh, uint cbwh);
            [DllImport("winmm.dll")] public static extern uint waveOutClose(IntPtr hwo);

            [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vKey);
        }
    }
}
