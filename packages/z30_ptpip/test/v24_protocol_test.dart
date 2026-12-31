import 'dart:typed_data';
import 'package:test/test.dart';
import 'package:z30_ptpip/z30_ptpip.dart';

void main() {
  test('ModeLookState 64-byte round-trip and poseStyleFlags decode', () {
    final slots = List<int>.generate(11, (i) => (1 | ((i * 3) << 1) | ((i % 10) << 7) | ((32 - i) << 11)) & 0x1FFFFFFF);
    final camIds = [0, 1, 15, 32, 0, 64, 0, 3, 17, 63, 0];
    const poseStyle = 1 | (2 << 1) | (1 << 3); // mirror + cyan + 115%
    final state = ModeLookState(
      enabled: true,
      currentDialMode: 7,
      poseStyleFlags: poseStyle,
      slots: slots,
      camIds: camIds,
    );
    final raw = state.toBytes();
    expect(raw.length, 64);
    expect(raw[0], 1);
    expect(raw[1], 7);
    expect(raw[2], poseStyle);

    final decoded = ModeLookState.fromBytes(raw);
    expect(decoded.enabled, isTrue);
    expect(decoded.currentDialMode, 7);
    expect(decoded.poseMirror, isTrue);
    expect(decoded.poseColorIdx, 2);
    expect(decoded.poseScaleIdx, 1);
    expect(decoded.slots, slots);
    expect(decoded.camIds, camIds);
  });

  test('ModeLookState supports 13-step 70%-130% scale and clamps >12 to 0', () {
    for (var idx = 0; idx <= ModeLookState.poseScaleMaxIdx; idx++) {
      final raw = Uint8List(64);
      raw[2] = (idx << 3) | (2 << 1) | 1;
      final dec = ModeLookState.fromBytes(raw);
      expect(dec.poseScaleIdx, idx);
      expect(dec.poseScalePct, ModeLookState.poseScalePcts[idx]);
      expect(ModeLookState.scaleIdxForPct(dec.poseScalePct), idx);
    }
    final invalid = Uint8List(64);
    invalid[2] = 13 << 3;
    expect(ModeLookState.fromBytes(invalid).poseScaleIdx, 0);
    expect(ModeLookState.fromBytes(invalid).poseScalePct, 100);
  });

  test('ModeLookState 112-byte round-trip with U1/U2/U3 shooting recipes', () {
    const u1 = UProfileRecipe(
      enabled: true,
      focusMode: 2, // AF-C
      afArea: 8,    // Auto-area People (601)
      releaseMode: 2, // CL
      silentPhoto: 1, // OFF
      metering: 1,  // Matrix
      autoIso: 2,   // ON
      adl: 2,       // Auto
      quality: 4,   // RAW+Fine
      wb: 2,        // Natural Auto
      skin: 2,      // Low
      soft: 2,      // White Mist Low
      grain: 1,     // OFF
      hintBaseMode: 3, // A
      presetId: 1,
    );
    final st = ModeLookState(
      enabled: true,
      currentDialMode: 7,
      poseStyleFlags: 0,
      slots: List.filled(11, 0),
      camIds: List.filled(11, 0),
      uProfiles: const [u1, UProfileRecipe(), UProfileRecipe()],
      hasUProfiles: true,
    );
    final raw = st.toBytes();
    expect(raw.length, 112);
    final dec = ModeLookState.fromBytes(raw);
    expect(dec.hasUProfiles, isTrue);
    expect(dec.uProfiles[0].enabled, isTrue);
    expect(dec.uProfiles[0].focusMode, 2);
    expect(dec.uProfiles[0].afArea, 8);
    expect(dec.uProfiles[0].adl, 2);
    expect(dec.uProfiles[0].quality, 4);
    expect(dec.uProfiles[0].wb, 2);
    expect(dec.uProfiles[0].skin, 2);
    expect(dec.uProfiles[0].soft, 2);
    expect(dec.uProfiles[0].hintBaseMode, 3);
    expect(dec.uProfiles[1].isEmpty, isTrue);
  });

  test('v24 opcode constants match protocol contract', () {
    expect(WlExtOp.slotOp, 0x9F8C);
    expect(WlExtOp.modeLookGet, 0x9F8D);
    expect(WlSlotOp.delete, 1);
    expect(WlSlotOp.swap, 2);
    expect(WlSlotKind.np3, 1);
    expect(WlSlotKind.lut, 2);
    expect(StaTcpClient.cmdSlotOp, 0x17);
    expect(StaTcpClient.cmdModeLookGet, 0x18);
  });
}
