/// PTP/IP framing & Nikon Z30 HaloLab custom opcodes.
/// Matches `docs/protocol-contract.md`.
class PtpIpPacketType {
  static const int initCommandRequest = 0x0001;
  static const int initCommandAck = 0x0002;
  static const int initEventRequest = 0x0003;
  static const int initEventAck = 0x0004;
  static const int initFail = 0x0005;
  static const int cmdRequest = 0x0006;
  static const int cmdResponse = 0x0007;
  static const int event = 0x0008;
  static const int startData = 0x0009;
  static const int data = 0x000A;
  static const int cancel = 0x000B;
  static const int endData = 0x000C;
  static const int probeRequest = 0x000D;
  static const int probeResponse = 0x000E;
}

class PtpStandardOp {
  static const int getDeviceInfo = 0x1001;
  static const int openSession = 0x1002;
  static const int closeSession = 0x1003;
  static const int getStorageIds = 0x1004;
  static const int getStorageInfo = 0x1005;
  static const int getObjectHandles = 0x1007;
  static const int getObjectInfo = 0x1008;
  static const int getObject = 0x1009;
  static const int getThumb = 0x100A;
  static const int initiateCapture = 0x100E;
  static const int getPartialObject = 0x101B;
}

/// Standard Nikon Z-series Live View & remote shutter opcodes over PTP/IP.
class PtpNikonOp {
  static const int afDrive = 0x90C1;
  static const int deviceReady = 0x90C8;
  static const int startLiveView = 0x9201;
  static const int endLiveView = 0x9202;
  static const int getLiveViewImage = 0x9203;
  static const int initiateCaptureRecInMedia = 0x9207;
}

/// Resident loader file transfer opcodes (`debug_ptp.py`).
class WlResidentOp {
  static const int beginWrite = 0x9FF2;
  static const int writeChunk = 0x9FF3;
  static const int commitWrite = 0x9FF4;
  static const int abortWrite = 0x9FF5;
  static const int readFile = 0x9FF6;
}

/// Extended `WL.PATCH` opcodes registered via `S_EXT_HANDLER (+0x60)`.
class WlExtOp {
  static const int getCaps = 0x9F80;
  static const int beginWrite = 0x9F81;
  static const int writeChunk = 0x9F82;
  static const int commitWrite = 0x9F83;
  static const int abortWrite = 0x9F84;
  static const int reload = 0x9F85;
  static const int statLive = 0x9F86;
  static const int readLive = 0x9F87;
  static const int paramGet = 0x9F88;
  static const int paramSet = 0x9F89;
  static const int imenuGet = 0x9F8A;
  static const int imenuSet = 0x9F8B;
  static const int slotOp = 0x9F8C;
  static const int modeLookGet = 0x9F8D;
}

class WlSlotOp {
  static const int delete = 1;
  static const int swap = 2;
}

class WlSlotKind {
  static const int np3 = 1;
  static const int lut = 2;
}

class WlReloadMask {
  static const int autoPending = 0;
  static const int pose = 1 << 0;
  static const int np3 = 1 << 1;
  static const int lut = 1 << 2;
  static const int cams = 1 << 3;
  static const int sound = 1 << 4;
  static const int all = pose | np3 | lut | cams | sound;
}

class PtpResponseCode {
  static const int ok = 0x2001;
  static const int generalError = 0x2002;
  static const int operationNotSupported = 0x2005;
  static const int incompleteTransfer = 0x2007;
  static const int invalidObjectHandle = 0x2009;
  static const int deviceBusy = 0x2019;
  static const int invalidParameter = 0x201D;
  static const int sessionAlreadyOpen = 0x201E;
  static const int liveViewNotStarted = 0xA004;
}
