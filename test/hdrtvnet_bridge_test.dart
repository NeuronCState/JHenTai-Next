import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/bridge/native_bridge_models.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';

void main() {
  test('OnnxModelStore exposes hdrtvnet-pp path and bridge method constant', () {
    expect(NativeBridgeMethod.readerEnhanceHdrtvnet, 'reader.enhanceHdrtvnet');
    expect(OnnxModelStore.hdrtvnetManifestId, 'hdrtvnet-pp');
  });
}
