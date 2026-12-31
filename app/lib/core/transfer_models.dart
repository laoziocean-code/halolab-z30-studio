import 'dart:convert';
import 'dart:io';

/// Scan range filter (defaults to [ScanRange.today] for fast, focused browsing).
enum ScanRange {
  today('今天'),
  last3Days('近3天'),
  thisWeek('本周'),
  recent100('近100张'),
  all('全部');

  const ScanRange(this.label);
  final String label;

  /// Returns the inclusive local cutoff timestamp, or `null` for count/all ranges.
  DateTime? cutoffDate({DateTime? now}) {
    final n = now ?? DateTime.now();
    final todayStart = DateTime(n.year, n.month, n.day);
    return switch (this) {
      ScanRange.today => todayStart,
      ScanRange.last3Days => todayStart.subtract(const Duration(days: 2)),
      ScanRange.thisWeek => todayStart.subtract(Duration(days: n.weekday - 1)),
      ScanRange.recent100 => null,
      ScanRange.all => null,
    };
  }
}

enum ExportFormatPref {
  jpgOrLive('JPG/实况'),
  rawOnly('仅RAW'),
  both('全存');

  const ExportFormatPref(this.label);
  final String label;
}

class CameraFilePart {
  const CameraFilePart({
    required this.handle,
    required this.filename,
    required this.sizeBytes,
    this.folderNum,
    this.fileNum,
    this.captureDate,
  });

  final int handle;
  final String filename;
  final int sizeBytes;
  final int? folderNum;
  final int? fileNum;
  final DateTime? captureDate;

  String get extUpper {
    final dot = filename.lastIndexOf('.');
    return dot >= 0 ? filename.substring(dot + 1).toUpperCase() : '';
  }

  bool get isLive => filename.toUpperCase().startsWith('LVP_');
  bool get isRaw => extUpper == 'NEF' || extUpper == 'DNG';
  bool get isVideo => extUpper == 'MOV' || extUpper == 'MP4';
  bool get isJpg => !isLive && (extUpper == 'JPG' || extUpper == 'JPEG');
}

class GpsCoord {
  const GpsCoord({
    required this.lat,
    required this.lng,
    this.alt,
    this.accuracy,
    this.capturedAtMs,
  });

  final double lat;
  final double lng;
  final double? alt;
  final double? accuracy;
  final int? capturedAtMs;
}

/// Aggregated camera asset grouping `DSC_xxxx.JPG` + `DSC_xxxx.NEF`;
/// `LVP_xxxx.JPG` (Live Photo) stays standalone so it never mixes with RAW/JPG.
class CameraAsset {
  CameraAsset({
    required this.groupKey,
    required this.number,
    this.folderNum,
    this.jpg,
    this.raw,
    this.live,
    this.video,
    this.selected = false,
    this.starred = false,
    this.capturedGps,
  });

  final String groupKey;
  final int number;
  final int? folderNum;
  CameraFilePart? jpg;
  CameraFilePart? raw;
  CameraFilePart? live;
  CameraFilePart? video;
  bool selected;
  bool starred;
  GpsCoord? capturedGps;

  static final RegExp filePattern = RegExp(r'^(DSC|LVP|MON)_(\d{4,})\.(\w+)$', caseSensitive: false);

  CameraFilePart get primaryPart => live ?? jpg ?? raw ?? video!;

  String get displayName => primaryPart.filename;

  DateTime? get captureDate => live?.captureDate ?? jpg?.captureDate ?? raw?.captureDate ?? video?.captureDate;

  bool get hasLive => live != null;
  bool get hasRaw => raw != null;
  bool get hasJpg => jpg != null;
  bool get isVideo => video != null && jpg == null && live == null && raw == null;

  int get totalBytes =>
      (jpg?.sizeBytes ?? 0) + (raw?.sizeBytes ?? 0) + (live?.sizeBytes ?? 0) + (video?.sizeBytes ?? 0);

  String get badgeText {
    if (isVideo) return 'MOV';
    if (hasLive && hasRaw) return 'LIVE+RAW';
    if (hasRaw && hasJpg) return 'RAW+JPG';
    if (hasLive) return 'LIVE';
    if (hasRaw) return 'NEF';
    return 'JPG';
  }

  List<CameraFilePart> filesForExport(ExportFormatPref pref) {
    if (isVideo && video != null) return [video!];
    final out = <CameraFilePart>[];
    switch (pref) {
      case ExportFormatPref.jpgOrLive:
        if (live != null) {
          out.add(live!);
        } else if (jpg != null) {
          out.add(jpg!);
        } else if (raw != null) {
          out.add(raw!);
        }
        break;
      case ExportFormatPref.rawOnly:
        if (raw != null) out.add(raw!);
        break;
      case ExportFormatPref.both:
        if (live != null) out.add(live!);
        if (jpg != null && (live == null || jpg!.filename != live!.filename)) out.add(jpg!);
        if (raw != null) out.add(raw!);
        if (video != null) out.add(video!);
        break;
    }
    return out;
  }

  /// Merges raw flat camera parts: `DSC_xxxx.JPG` + `DSC_xxxx.NEF` share one group,
  /// while `LVP_xxxx.JPG` (Live Photo) stays completely separate for clean management & playback.
  static List<CameraAsset> mergeParts(List<CameraFilePart> parts) {
    final map = <String, CameraAsset>{};
    for (final p in parts) {
      final m = filePattern.firstMatch(p.filename);
      final num = m != null ? (int.tryParse(m.group(2)!) ?? p.handle) : p.handle;
      final folder = p.folderNum ?? 0;
      final key = p.isLive
          ? (m != null ? 'L_${folder}_$num' : 'LH_${p.handle}')
          : (m != null ? '${folder}_$num' : 'H_${p.handle}');
      final asset = map.putIfAbsent(
        key,
        () => CameraAsset(groupKey: key, number: num, folderNum: p.folderNum),
      );
      if (p.isLive) {
        asset.live = p;
      } else if (p.isRaw) {
        asset.raw = p;
      } else if (p.isVideo) {
        asset.video = p;
      } else {
        asset.jpg = p;
      }
    }
    final list = map.values.toList();
    list.sort((a, b) {
      final ta = a.captureDate;
      final tb = b.captureDate;
      if (ta != null && tb != null) {
        final c = tb.compareTo(ta);
        if (c != 0) return c;
      }
      return b.number.compareTo(a.number);
    });
    return list;
  }
}

sealed class GridEntry {
  const GridEntry();
}

class SingleGridEntry extends GridEntry {
  const SingleGridEntry(this.asset);
  final CameraAsset asset;
}

class BurstGridEntry extends GridEntry {
  const BurstGridEntry(this.assets);
  final List<CameraAsset> assets;
}

/// Groups consecutive shots within 2 seconds into burst stacks when cluster size >= 3.
List<GridEntry> groupAssetsWithBursts(
  List<CameraAsset> sortedDesc, {
  bool collapseBursts = true,
}) {
  if (!collapseBursts || sortedDesc.length < 3) {
    return [for (final a in sortedDesc) SingleGridEntry(a)];
  }
  final out = <GridEntry>[];
  var i = 0;
  while (i < sortedDesc.length) {
    final cluster = <CameraAsset>[sortedDesc[i]];
    var j = i + 1;
    while (j < sortedDesc.length) {
      final tPrev = cluster.last.captureDate;
      final tCurr = sortedDesc[j].captureDate;
      if (tPrev != null && tCurr != null && (tPrev.difference(tCurr)).abs() <= const Duration(seconds: 2)) {
        cluster.add(sortedDesc[j]);
        j++;
      } else {
        break;
      }
    }
    if (cluster.length >= 3) {
      out.add(BurstGridEntry(cluster));
    } else {
      for (final a in cluster) {
        out.add(SingleGridEntry(a));
      }
    }
    i = j;
  }
  return out;
}

/// Filters assets according to [range]. When [anchorToNewestOnSkew] is true and camera clock
/// skew exceeds 1 day, relative ranges (`today`/`last3Days`/`thisWeek`) anchor to the newest
/// camera shot date instead of phone clock so "Today" still shows the latest shooting day.
List<CameraAsset> filterAssetsByRange(
  List<CameraAsset> sortedDesc,
  ScanRange range, {
  DateTime? now,
  bool anchorToNewestOnSkew = true,
}) {
  if (range == ScanRange.all) return sortedDesc;
  if (range == ScanRange.recent100) {
    return sortedDesc.length <= 100 ? sortedDesc : sortedDesc.sublist(0, 100);
  }
  var refNow = now ?? DateTime.now();
  if (anchorToNewestOnSkew && detectClockSkewDays(sortedDesc, now: refNow) > 1) {
    DateTime? newest;
    for (final a in sortedDesc) {
      final t = a.captureDate;
      if (t != null && (newest == null || t.isAfter(newest))) newest = t;
    }
    if (newest != null) refNow = newest;
  }
  final cutoff = range.cutoffDate(now: refNow)!;
  return sortedDesc.where((a) {
    final t = a.captureDate;
    return t != null && !t.isBefore(cutoff);
  }).toList();
}

/// Returns absolute day difference between newest camera photo date and phone date, or 0.
int detectClockSkewDays(List<CameraAsset> assets, {DateTime? now}) {
  final n = now ?? DateTime.now();
  DateTime? newest;
  for (final a in assets) {
    final t = a.captureDate;
    if (t != null && (newest == null || t.isAfter(newest))) {
      newest = t;
    }
  }
  if (newest == null) return 0;
  final dNow = DateTime(n.year, n.month, n.day);
  final dCam = DateTime(newest.year, newest.month, newest.day);
  return dNow.difference(dCam).inDays.abs();
}

class LedgerRecord {
  const LedgerRecord({
    required this.filename,
    required this.sizeBytes,
    required this.transferredAt,
    required this.savedPath,
    this.contentUri = '',
    this.localCachePath = '',
    this.format = 'JPG',
    this.gpsLat,
    this.gpsLng,
  });

  final String filename;
  final int sizeBytes;
  final DateTime transferredAt;
  final String savedPath;
  final String contentUri;
  final String localCachePath;
  final String format;
  final double? gpsLat;
  final double? gpsLng;

  bool get hasGps => gpsLat != null && gpsLng != null;

  String get gpsSummary {
    if (!hasGps) return '';
    final ns = gpsLat! >= 0 ? 'N' : 'S';
    final ew = gpsLng! >= 0 ? 'E' : 'W';
    return '${gpsLat!.abs().toStringAsFixed(4)}°$ns, ${gpsLng!.abs().toStringAsFixed(4)}°$ew';
  }

  String get key => '${filename.toUpperCase()}:$sizeBytes';

  Map<String, dynamic> toJson() => {
        'filename': filename,
        'sizeBytes': sizeBytes,
        'transferredAt': transferredAt.toIso8601String(),
        'savedPath': savedPath,
        'contentUri': contentUri,
        'localCachePath': localCachePath,
        'format': format,
        if (gpsLat != null) 'gpsLat': gpsLat,
        if (gpsLng != null) 'gpsLng': gpsLng,
      };

  static LedgerRecord fromJson(Map<String, dynamic> m) => LedgerRecord(
        filename: m['filename']?.toString() ?? '',
        sizeBytes: (m['sizeBytes'] as num?)?.toInt() ?? 0,
        transferredAt: DateTime.tryParse(m['transferredAt']?.toString() ?? '') ?? DateTime.now(),
        savedPath: m['savedPath']?.toString() ?? '',
        contentUri: m['contentUri']?.toString() ?? '',
        localCachePath: m['localCachePath']?.toString() ?? '',
        format: m['format']?.toString() ?? 'JPG',
        gpsLat: (m['gpsLat'] as num?)?.toDouble(),
        gpsLng: (m['gpsLng'] as num?)?.toDouble(),
      );
}

class LedgerPeriodGroup {
  const LedgerPeriodGroup({
    required this.label,
    required this.records,
  });

  final String label;
  final List<LedgerRecord> records;

  int get count => records.length;
  double get totalMb => records.fold<int>(0, (s, r) => s + r.sizeBytes) / (1024 * 1024);
}

/// Persistent transfer history ledger stored in `<appFilesDir>/transfer_history.json`.
class TransferLedger {
  final List<LedgerRecord> records = [];
  final Set<String> _keys = {};

  void add(LedgerRecord record) {
    if (_keys.add(record.key)) {
      records.insert(0, record);
    }
  }

  void remove(LedgerRecord record) {
    records.removeWhere((r) => r.key == record.key);
    _keys.remove(record.key);
  }

  void clear() {
    records.clear();
    _keys.clear();
  }

  bool isPartTransferred(CameraFilePart part) =>
      _keys.contains('${part.filename.toUpperCase()}:${part.sizeBytes}');

  bool isTransferred(CameraAsset asset) {
    final p = asset.live ?? asset.jpg ?? asset.raw ?? asset.video;
    if (p == null) return false;
    return isPartTransferred(p);
  }

  int todayCount({DateTime? now}) {
    final n = now ?? DateTime.now();
    final start = DateTime(n.year, n.month, n.day);
    return records.where((r) => !r.transferredAt.isBefore(start)).length;
  }

  List<LedgerPeriodGroup> groupedByPeriod({DateTime? now}) {
    final n = now ?? DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    final yesterday = today.subtract(const Duration(days: 1));
    final weekStart = today.subtract(Duration(days: n.weekday - 1));

    final gToday = <LedgerRecord>[];
    final gYesterday = <LedgerRecord>[];
    final gWeek = <LedgerRecord>[];
    final gEarlier = <LedgerRecord>[];

    final sorted = List<LedgerRecord>.from(records)
      ..sort((a, b) => b.transferredAt.compareTo(a.transferredAt));
    for (final r in sorted) {
      final d = DateTime(r.transferredAt.year, r.transferredAt.month, r.transferredAt.day);
      if (!d.isBefore(today)) {
        gToday.add(r);
      } else if (!d.isBefore(yesterday)) {
        gYesterday.add(r);
      } else if (!d.isBefore(weekStart)) {
        gWeek.add(r);
      } else {
        gEarlier.add(r);
      }
    }
    return [
      LedgerPeriodGroup(label: '今天', records: gToday),
      LedgerPeriodGroup(label: '昨天', records: gYesterday),
      LedgerPeriodGroup(label: '本周', records: gWeek),
      LedgerPeriodGroup(label: '更早', records: gEarlier),
    ];
  }

  String toJsonString() => jsonEncode(records.map((r) => r.toJson()).toList());

  void loadFromJsonString(String raw) {
    records.clear();
    _keys.clear();
    final decoded = jsonDecode(raw);
    if (decoded is! List) return;
    for (final item in decoded) {
      if (item is Map) {
        final rec = LedgerRecord.fromJson(Map<String, dynamic>.from(item));
        if (rec.filename.isNotEmpty && _keys.add(rec.key)) {
          records.add(rec);
        }
      }
    }
  }

  Future<void> loadFromFile(File file) async {
    try {
      if (await file.exists()) {
        loadFromJsonString(await file.readAsString());
      }
    } catch (_) {}
  }

  Future<void> saveToFile(File file) async {
    try {
      await file.parent.create(recursive: true);
      await file.writeAsString(toJsonString());
    } catch (_) {}
  }
}
