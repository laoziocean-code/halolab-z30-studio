import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/features/portrait/portrait_models.dart';

void main() {
  test(
      'M2b skin/eyes/mouth/backdrop/dodgeBurn params and subjectMatting roundtrip',
      () {
    const s = PortraitEditState(
      revision: 7,
      skin: PortraitSkinParams(
        smooth: 0.5,
        faceSmooth: 0.6,
        neckSmooth: 0.3,
        bodySmooth: 0.2,
        oilControl: 0.4,
        protectMoles: false,
        moleThreshold: 18.0,
      ),
      eyes: PortraitEyesParams(
          darkCircle: 0.5, eyeBag: 0.4, eyeWhite: 0.3, redness: 0.2),
      mouth: PortraitMouthParams(
          teethWhiten: 0.7, lipColor: 0.3, lipHue: -0.2, lipSaturation: 0.4),
      backdrop: PortraitBackdropParams(amount: 0.4, brightness: -0.3),
      dodgeBurn: PortraitDodgeBurnParams(amount: 0.3, dodge: 0.4, burn: 0.2),
      subjectMatting: 'selfie_only',
    );
    final params = s.toParamsJson();
    expect(params['subjectMatting'], 'selfie_only');
    expect((params['eyes'] as Map)['darkCircle'], 0.5);
    expect((params['mouth'] as Map)['teethWhiten'], 0.7);
    expect((params['skin'] as Map)['moleThreshold'], 18.0);

    final restored = PortraitEditState.fromJson(s.toJson());
    expect(restored.subjectMatting, 'selfie_only');
    expect(restored.skin.faceSmooth, 0.6);
    expect(restored.skin.protectMoles, isFalse);
    expect(restored.eyes.redness, 0.2);
    expect(restored.mouth.lipHue, -0.2);
    expect(restored.backdrop.brightness, -0.3);
    expect(restored.dodgeBurn.burn, 0.2);

    // Legacy sidecar without new keys falls back to safe defaults.
    final legacy = PortraitEditState.fromJson({
      'schemaVersion': 1,
      'params': {
        'eyes': {'amount': 0.3},
        'skin': {'smooth': 0.4},
      }
    });
    expect(legacy.subjectMatting, 'selfie_only');
    expect(legacy.eyes.amount, 0.3);
    expect(legacy.eyes.darkCircle, 0.0);
    expect(legacy.skin.texturePreserve, 0.65);
  });
}
