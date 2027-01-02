import 'package:flutter_test/flutter_test.dart';
import 'package:halolab_z30_studio/features/portrait/portrait_history.dart';
import 'package:halolab_z30_studio/features/portrait/portrait_models.dart';

void main() {
  test('portrait history undo/redo covers per-face faceParams and selection', () {
    var now = DateTime(2027, 1, 1, 10);
    final history = PortraitHistory(
      clock: () => now,
      mergeWindow: const Duration(milliseconds: 800),
    );

    final faceEdit = const PortraitEditState(revision: 1).copyWith(
      selectedFaceId: 'face_0',
      faceParams: {
        'face_0': {
          'skin': {'smooth': 0.4},
        },
      },
    );
    history.push(faceEdit);
    now = now.add(const Duration(seconds: 1));
    final globalEdit = faceEdit.copyWith(
      selectedFaceId: null,
      tone: const PortraitToneParams(exposureEv: 0.5),
    );
    history.push(globalEdit);

    expect(history.canUndo, isTrue);
    final undo1 = history.undo()!;
    expect(undo1.selectedFaceId, 'face_0');
    expect(undo1.faceParams['face_0']?['skin'], {'smooth': 0.4});
    expect(undo1.toParamsJson()['faceParams'], isNotNull);

    final undo2 = history.undo();
    expect(undo2, isNotNull);
    expect(undo2!.selectedFaceId, isNull);
    expect(undo2.faceParams, isEmpty);
    expect(history.canUndo, isFalse);

    expect(history.redo(), isNotNull);
    expect(history.redo(), isNotNull);
    expect(history.current.selectedFaceId, isNull);
    expect(history.current.tone.exposureEv, 0.5);

    // New branch after undo clears redo.
    history.undo();
    history.push(const PortraitEditState(revision: 9, opacity: 0.5));
    expect(history.canRedo, isFalse);
    history.reset(const PortraitEditState(revision: 1));
    expect(history.canUndo, isFalse);
    expect(history.length, 1);
  });

  test('PortraitEditState serializes faceParams and selectedFaceId round-trip', () {
    final state = const PortraitEditState()
        .copyWith(selectedFaceId: 'f2', faceParams: {
      'f2': {
        'eyes': {'amount': 0.7}
      }
    });
    final restored = PortraitEditState.fromJson(state.toJson());
    expect(restored.selectedFaceId, 'f2');
    expect(restored.faceParams['f2']?['eyes'], {'amount': 0.7});
    expect(restored.toParamsJson()['selectedFaceId'], 'f2');
  });
}
