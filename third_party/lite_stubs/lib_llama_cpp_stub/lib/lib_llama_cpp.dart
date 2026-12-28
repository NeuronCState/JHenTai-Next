// Pure-Dart zero-native-binary stub for JHenTai Lite edition.
// Allows compiling without linking lib_llama_cpp native frameworks (7-16 MB saved).

library;

class LlamaModelConfig {
  final String modelPath;
  final int? contextSize;
  final int? gpuLayerCount;
  final int? batchSize;
  final int? microBatchSize;
  final int? threadCount;
  final int? batchThreadCount;
  final int? flashAttention;
  final int? cacheTypeK;
  final int? cacheTypeV;
  final String? mmprojPath;
  final bool mmprojUseGpu;

  const LlamaModelConfig({
    required this.modelPath,
    this.contextSize = 2048,
    this.gpuLayerCount = 0,
    this.batchSize,
    this.microBatchSize,
    this.threadCount,
    this.batchThreadCount,
    this.flashAttention,
    this.cacheTypeK,
    this.cacheTypeV,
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

class LlamaMessage {
  final String role;
  final Object content;
  const LlamaMessage({required this.role, required this.content});
}

sealed class LlamaCommand {
  const LlamaCommand();
}

class LlamaLoadModelCommand extends LlamaCommand {
  final String modelPath;
  final int? contextSize;
  final int? gpuLayerCount;
  final int? batchSize;
  final int? microBatchSize;
  final int? threadCount;
  final int? batchThreadCount;
  final int? flashAttention;
  final int? cacheTypeK;
  final int? cacheTypeV;
  final String? mmprojPath;
  final bool mmprojUseGpu;

  const LlamaLoadModelCommand({
    required this.modelPath,
    this.contextSize,
    this.gpuLayerCount,
    this.batchSize,
    this.microBatchSize,
    this.threadCount,
    this.batchThreadCount,
    this.flashAttention,
    this.cacheTypeK,
    this.cacheTypeV,
    this.mmprojPath,
    this.mmprojUseGpu = false,
  });
}

class LlamaGenerateCommand extends LlamaCommand {
  final String prompt;
  final int? maxTokens;
  final double? temperature;
  final double? topP;
  final List<String> stop;

  const LlamaGenerateCommand({
    required this.prompt,
    this.maxTokens,
    this.temperature,
    this.topP,
    this.stop = const <String>[],
  });
}

class LlamaGenerateMessagesCommand extends LlamaCommand {
  final List<LlamaMessage> messages;
  final int? maxTokens;
  final double? temperature;
  final double? topP;
  final List<String> stop;

  const LlamaGenerateMessagesCommand({
    required this.messages,
    this.maxTokens,
    this.temperature,
    this.topP,
    this.stop = const <String>[],
  });
}

class LlamaDisposeCommand extends LlamaCommand {
  const LlamaDisposeCommand();
}

sealed class LlamaResponse {
  const LlamaResponse();
}

class LlamaTokenResponse extends LlamaResponse {
  final String text;
  const LlamaTokenResponse({this.text = ''});
}

class LlamaErrorResponse extends LlamaResponse {
  final String message;
  const LlamaErrorResponse({this.message = ''});
}

class LlamaDoneResponse extends LlamaResponse {
  const LlamaDoneResponse();
}

class LlamaReadyResponse extends LlamaResponse {
  const LlamaReadyResponse();
}

class LlamaStateChangedResponse extends LlamaResponse {
  const LlamaStateChangedResponse();
}

class LlamaToolCallResponse extends LlamaResponse {
  const LlamaToolCallResponse();
}

class ResidentLlamaEngine {
  bool _closed = false;
  bool get isClosed => _closed;

  Stream<LlamaResponse> transform(Stream<LlamaCommand> commands) =>
      Stream<LlamaResponse>.error(
        UnsupportedError('llama.cpp is not bundled in Lite edition'),
      );

  Future<void> close() async {
    _closed = true;
  }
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
