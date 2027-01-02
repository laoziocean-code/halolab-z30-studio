import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/core/camera_sim.dart';

void main() {
  group('CameraSimConstants.suggestPresetName', () {
    test('keeps short ASCII names unchanged and normalizes whitespace', () {
      expect(CameraSimConstants.suggestPresetName('Vitality Film'), 'Vitality Film');
      expect(CameraSimConstants.suggestPresetName('  Air   Green  '), 'Air Green');
      expect(CameraSimConstants.suggestPresetName('1234567890123456'), '1234567890123456');
    });

    test('drops trailing author/variant underscore suffixes when over 16 chars', () {
      expect(CameraSimConstants.suggestPresetName('BleachBlue_Aparupa'), 'BleachBlue');
      expect(CameraSimConstants.suggestPresetName('ClrMode_TealOr_01a'), 'ClrMode_TealOr');
      expect(CameraSimConstants.suggestPresetName('CallItLove_Faloo Mi'), 'CallItLove');
      expect(CameraSimConstants.suggestPresetName('EmotionalB&W_Wazika'), 'EmotionalB&W');
    });

    test('truncates cleanly to <=16 chars and strips trailing separators', () {
      expect(CameraSimConstants.suggestPresetName('Negative Cyan 01a'), 'Negative Cyan 01');
      expect(CameraSimConstants.suggestPresetName('Cinematic Night-Red'), 'Cinematic Night');
      expect(CameraSimConstants.suggestPresetName('Movie Green Orange'), 'Movie Green Oran');
    });

    test('returns null for pure CJK / non-ASCII titles so callers preserve old name', () {
      expect(CameraSimConstants.suggestPresetName('复古港风'), isNull);
      expect(CameraSimConstants.suggestPresetName('==='), isNull);
      expect(CameraSimConstants.suggestPresetName('   '), isNull);
    });

    test('strips embedded non-ASCII and equals characters', () {
      expect(CameraSimConstants.suggestPresetName('Portra 400 胶片='), 'Portra 400');
    });
  });
}
