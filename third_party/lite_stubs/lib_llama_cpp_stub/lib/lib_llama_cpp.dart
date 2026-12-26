// Pure-Dart zero-native-binary stub for JHenTai Lite edition.
// Allows compiling without linking lib_llama_cpp native frameworks (7-16 MB saved).

library;

class LlamaModelConfig {
  final String modelPath;
  final int contextSize;
  final int gpuLayerCount;
  final String? mmprojPath;
  final bool mmprojUseGpu;

  const LlamaModelConfig({
    required this.modelPath,
    this.contextSize = 2048,
    this.gpuLayerCount = 0,
    this.mmprojPath,
    this.mmprojUseGpu = false,
  });
}

abstract class LlamaContentPart {
  const LlamaContentPart();
}

class LlamaTextPart extends LlamaContentPart {
  final String text;
  const LlamaTextPart(this.text);
}

class LlamaImageFilePart extends LlamaContentPart {
  final String path;
  const LlamaImageFilePart({required this.path});
}

class LlamaChatMessage {
  final String role;
  final Object content;
  const LlamaChatMessage({required this.role, required this.content});
}

class LlamaResponseObject {
  final String outputText;
  const LlamaResponseObject({this.outputText = ''});
}

class LlamaResponsesApi {
  Future<LlamaResponseObject> create({
    required String model,
    required Object input,
    String? instructions,
    List<String>? stop,
    int? maxOutputTokens,
    double? temperature,
    double? topP,
  }) async =>
      throw UnsupportedError('llama.cpp is not bundled in Lite edition');
}

class LlamaOpenAIClient {
  final Map<String, LlamaModelConfig> models;
  final LlamaResponsesApi responses = LlamaResponsesApi();

  LlamaOpenAIClient({required this.models});
}
