// Pure-Dart zero-native-binary stub for JHenTai Lite edition.
// Allows compiling without linking onnxruntime native libraries (~50 MB saved)
// while keeping Apple Vision OCR and Apple Translation intact.
// ignore_for_file: constant_identifier_names

library;

enum OrtProvider {
  ACL,
  ARM_NN,
  AZURE,
  CORE_ML,
  CPU,
  CUDA,
  DIRECT_ML,
  DNNL,
  NNAPI,
  OPEN_VINO,
  QNN,
  ROCM,
  TENSOR_RT,
  XNNPACK,
  WEB_ASSEMBLY,
  WEB_GL,
  WEB_GPU,
  WEB_NN,
}

enum OrtDataType {
  float32,
  float16,
  int32,
  int64,
  int16,
  int8,
  uint8,
  uint16,
  uint32,
  uint64,
  bool,
  string,
  complex64,
  complex128,
  bfloat16,
}

class OrtModelMetadata {
  final String? producerName;
  final String? graphName;
  final String? domain;
  final String? description;
  final int? version;
  final Map<String, String> customMetadataMap;

  const OrtModelMetadata({
    this.producerName,
    this.graphName,
    this.domain,
    this.description,
    this.version,
    this.customMetadataMap = const <String, String>{},
  });
}

class OrtRunOptions {
  final int? logSeverityLevel;
  final int? logVerbosityLevel;
  final bool? terminate;

  OrtRunOptions({
    this.logSeverityLevel,
    this.logVerbosityLevel,
    this.terminate,
  });

  Map<String, dynamic> toMap() => <String, dynamic>{};
}

class OrtSessionOptions {
  final int? intraOpNumThreads;
  final int? interOpNumThreads;
  final List<OrtProvider>? providers;
  final bool? useArena;
  final int? deviceId;
  final Map<String, Map<String, String>>? providerOptions;
  final Map<String, String>? sessionConfigEntries;
  final String? mlComputeUnits;
  final bool? requireStaticShapes;
  final List<int>? inputShape;
  final int? memoryBudgetBytes;
  final Map<String, int>? freeDimensionOverrides;

  OrtSessionOptions({
    this.intraOpNumThreads,
    this.interOpNumThreads,
    this.providers,
    this.useArena,
    this.deviceId,
    this.providerOptions,
    this.sessionConfigEntries,
    this.mlComputeUnits,
    this.requireStaticShapes,
    this.inputShape,
    this.memoryBudgetBytes,
    this.freeDimensionOverrides,
  });

  Map<String, dynamic> toMap() => <String, dynamic>{};
}

class OrtValue {
  final String id;
  final OrtDataType dataType;
  final List<int> shape;

  OrtValue._({required this.id, required this.dataType, required this.shape});

  static Future<OrtValue> fromList(dynamic data, List<int> shape) async =>
      throw UnsupportedError('ONNX Runtime is not bundled in Lite edition');

  Future<OrtValue> to(OrtDataType targetType) async =>
      throw UnsupportedError('ONNX Runtime is not bundled in Lite edition');

  Future<List<dynamic>> asList() async =>
      throw UnsupportedError('ONNX Runtime is not bundled in Lite edition');

  Future<List<dynamic>> asFlattenedList() async =>
      throw UnsupportedError('ONNX Runtime is not bundled in Lite edition');

  Future<void> dispose() async {}
}

class OrtSession {
  final String id;
  final List<String> inputNames;
  final List<String> outputNames;

  OrtSession._({
    required this.id,
    required this.inputNames,
    required this.outputNames,
  });

  Future<Map<String, OrtValue>> run(
    Map<String, OrtValue> inputs, {
    OrtRunOptions? options,
  }) async =>
      throw UnsupportedError('ONNX Runtime is not bundled in Lite edition');

  Future<void> close() async {}

  Future<OrtModelMetadata> getMetadata() async => const OrtModelMetadata();

  Future<List<Map<String, dynamic>>> getInputInfo() async =>
      const <Map<String, dynamic>>[];

  Future<List<Map<String, dynamic>>> getOutputInfo() async =>
      const <Map<String, dynamic>>[];
}

class OnnxRuntime {
  Future<String?> getPlatformVersion() async => null;

  Future<List<OrtProvider>> getAvailableProviders() async =>
      const <OrtProvider>[];

  Future<Map<String, dynamic>> getRuntimeInfo() async =>
      const <String, dynamic>{
        'ortVersion': 'lite-stub',
        'providers': <String>[],
      };

  Future<OrtSession> createSession(
    String modelPath, {
    OrtSessionOptions? options,
  }) async =>
      throw UnsupportedError('ONNX Runtime is not bundled in Lite edition');

  Future<OrtSession> createSessionFromAsset(
    String assetKey, {
    OrtSessionOptions? options,
  }) async =>
      throw UnsupportedError('ONNX Runtime is not bundled in Lite edition');
}
