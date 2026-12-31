/// Target identifiers aligned with `docs/protocol-contract.md`.
enum WlResidentTarget {
  wlPatch(0, r'A:\Z30\WL.PATCH'),
  egBin(1, r'A:\EG209020.BIN');

  const WlResidentTarget(this.id, this.cameraPath);
  final int id;
  final String cameraPath;
}

enum WlExtKind {
  np3DirectIsp(1, 1, 32),
  photoLut(2, 1, 32),
  camNames(3, 0, 0),
  poseBin(4, 0, 0),
  shutterWav(5, 0, 5),
  poseNames(6, 0, 0),
  camsCfg(7, 0, 0),
  staWifiConf(8, 0, 0),
  qsPhonesTxt(9, 0, 0);

  const WlExtKind(this.id, this.minSlot, this.maxSlot);
  final int id;
  final int minSlot;
  final int maxSlot;

  /// Default threshold (5 MiB): larger files prompt SD reader sync first.
  static const int wifiWarnThresholdBytes = 5 * 1024 * 1024;
  static const int maxExtFileBytes = 80 * 1024 * 1024;

  bool isValidSlot(int slot) => slot >= minSlot && slot <= maxSlot;
}
