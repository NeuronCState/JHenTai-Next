import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/engine/engine_contract.dart';
import 'package:jhentai/src/service/engine/llama_server_translation_engine.dart';
import 'package:jhentai/src/service/engine/local_translation_model_catalog.dart';
import 'package:jhentai/src/service/engine/model_catalog.dart';

void main() {
  test('LlamaServerTranslationEngine ignores imagePath for text-only GGUF models', () async {
    final LlamaServerTranslationEngine engine = LlamaServerTranslationEngine();
    const ModelDescriptor textOnlyModel = ModelDescriptor(
      id: 'hy-mt2-1.8b-q4-k-m',
      kind: 'translation',
      version: '1.0',
      displayName: 'Text-only GGUF',
      description: 'No image projector',
      licenseName: 'MIT',
      licenseUrl: 'https://example.test/license',
      sourceProjectUrl: 'https://example.test',
      engineIds: <String>['llama-server-translation'],
      supportsImages: false,
      artifacts: <ModelArtifactDescriptor>[],
    );
    const TranslationEngineRequest request = TranslationEngineRequest(
      blocks: [],
      imagePath: '/tmp/non_existent_comic_page.webp',
      targetLanguage: '简体中文',
    );

    final dynamic content = await engine.messageContentForTesting(
      'Translate this line',
      request,
      textOnlyModel,
    );

    expect(content, 'Translate this line');
  });

  test('LlamaServerTranslationEngine never feeds imagePath even for multimodal GGUF models', () async {
    final LlamaServerTranslationEngine engine = LlamaServerTranslationEngine();
    const ModelDescriptor multimodalModel = ModelDescriptor(
      id: 'qwen3.5-4b-q4-k-m',
      kind: 'translation',
      version: '1.0',
      displayName: 'Multimodal GGUF',
      description: 'Has image projector',
      licenseName: 'Apache-2.0',
      licenseUrl: 'https://example.test/license',
      sourceProjectUrl: 'https://example.test',
      engineIds: <String>['llama-server-translation'],
      supportsImages: true,
      imageProjectorArtifactId: 'mmproj-f16',
      artifacts: <ModelArtifactDescriptor>[],
    );
    const TranslationEngineRequest request = TranslationEngineRequest(
      blocks: [],
      imagePath: '/tmp/non_existent_comic_page.webp',
      targetLanguage: '简体中文',
    );

    final dynamic content = await engine.messageContentForTesting(
      'Translate this line',
      request,
      multimodalModel,
    );

    expect(content, 'Translate this line');
  });

  test('LocalTranslationModelCatalog requires no mmproj artifacts', () {
    for (final ModelDescriptor model in LocalTranslationModelCatalog().models) {
      expect(model.supportsImages, isFalse, reason: model.id);
      expect(model.imageProjectorArtifactId, isNull, reason: model.id);
      for (final ModelArtifactDescriptor artifact in model.artifacts) {
        expect(artifact.id.startsWith('mmproj'), isFalse, reason: '${model.id}/${artifact.id}');
      }
    }
  });
}
