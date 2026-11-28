![platform](https://img.shields.io/badge/Platform-Android%20%7C%20iOS%20%7C%20Windows%20%7C%20macOS%20%7C%20Linux-brightgreen)
![last-commit](https://img.shields.io/github/last-commit/NeuronCState/JHenTai-Next)
[![releases](https://img.shields.io/github/v/release/NeuronCState/JHenTai-Next)](https://github.com/NeuronCState/JHenTai-Next/releases)
![license](https://img.shields.io/github/license/NeuronCState/JHenTai-Next)

# JHenTai-Next

[English](README.md) | [简体中文](README_cn.md) | [繁體中文](README_tw.md) | [日本語](README_ja.md) | [한국어](README_kr.md) | **Português (Brasil)**

Um cliente E-Hentai / ExHentai multiplataforma desenvolvido em Flutter, com suporte para **Android, iOS, Windows, macOS e Linux**.

**JHenTai-Next** é um fork ativo e independente baseado em [jiangtian616/JHenTai](https://github.com/jiangtian616/JHenTai), trazendo grandes evoluções em design de interface, tradução de imagens e super-resolução por IA no dispositivo, sincronização e computação distribuída via LAN entre dispositivos, além de melhorias de estabilidade no leitor e na rede.

---

## Melhorias e Atualizações em Relação ao JHenTai Original

### 1. Estilo Visual Apple & Experiência Desktop
- **Apple Visual Style Opcional (Multiplataforma)**: Tema monocromático de alto contraste no estilo Apple com barras de ferramentas e diálogos Liquid Glass, barra lateral translúcida no macOS e espaçamento refinado de controles.
- **Ergonomia Desktop no macOS**: Margem adequada para os botões de janela no leitor, tela inicial personalizada em Flutter e interações aprimoradas para desktop.

### 2. Pipeline de Tradução de Imagens, OCR & Inpainting
- **Motores de OCR e Tradução Desacoplados**:
  - **OCR**: **ONNX (PP-OCRv6)** no dispositivo, **Apple Live Text (Vision)** no iOS/macOS e suporte a layout de OCR vertical para mangás.
  - **Tradução**: **APIs compatíveis com OpenAI / Anthropic**, **Tradução Local da Apple** e **Modelos GGUF Locais** (executados em processo via runtime FFI unificado do `llama.cpp` em todas as plataformas suportadas).
- **Detecção de Balões & Tradução Contextual**: Segmentação/agrupamento opcional de balões de fala, tradução em lote com contexto, cache compactado de resultados OCR em gzip e persistência do ciclo de tradução por galeria.
- **Inpainting CTD + MI-GAN**: Máscara opcional de regiões de texto e reconstrução de fundo antes de renderizar a tradução sobreposta.

### 3. Hub Unificado de Inferência no Dispositivo & Super-Resolução
- **Hub Compartilhado de Backends**: Configuração única compartilhada entre OCR e Super-Resolução (**Real-ESRGAN / CUGAN**), com suporte a `Auto`, `CoreML`, `DirectML`, `CUDA`, `OpenVINO`, `Vulkan`, `XNNPACK`, `NNAPI` e fallback automático para CPU.
- **Execução em Worker Isolate**: Isola inferências pesadas de ONNX em worker isolates dedicados com proteções de estabilidade e suporte a tarefas de super-resolução interrompíveis e retomáveis no leitor.

### 4. LAN Sharing v2 & Computação Distribuída
- **Pareamento Confiável de Dispositivos**: Descoberta local via mDNS/Bonsoir com credenciais criptografadas e reconexão automática.
- **Sincronização Unificada de Estado e Configurações**: Sincroniza progresso de leitura, histórico de navegação, marcadores e configurações do aplicativo (com rastreamento de exclusões via tombstone) entre dispositivos pareados.
- **Transferência de Cache & Computação Compartilhada na LAN**: Transmite galerias e imagens em cache diretamente pela rede local (ignorando proxies para pares locais) e delega tarefas de OCR, tradução ou super-resolução para dispositivos mais capazes na mesma rede.

### 5. Leitor, Cache & Resiliência de Rede
- **Cache em Disco Inteligente & Fila de Pré-busca**: Limites configuráveis de espaço em cache com políticas de despejo, fila de pré-busca em disco sem decodificação no leitor, miniaturas proporcionais recuperáveis e controlador de novas tentativas para imagens travadas.
- **Monitor de Saúde da Rede & Proxy do Sistema**: Controle por domínio para limites de taxa e degradação (backoff de resfriamento `429`/`509`), detecção automática de mudanças no proxy do sistema operacional e interfaces de rede, além de coalescência de requisições de imagem.
- **CI Multiplataforma Ampliado**: Compilação e publicação automatizadas para Android, iOS, macOS, Windows e Linux (`x64` e `arm64`).

---

## Download & Instalação

Baixe a versão mais recente em [GitHub Releases](https://github.com/NeuronCState/JHenTai-Next/releases):

- **Android**: Baixe `JHenTai-Next-<version>-<abi>.apk` correspondente à arquitetura do dispositivo (`arm64-v8a` para a maioria dos aparelhos atuais, `armeabi-v7a` ou `x64`) e instale.
- **iOS**: Baixe `JHenTai-Next_<version>.ipa` e faça sideload/assinatura via AltStore, SideStore ou Sideloadly.
- **macOS**: Baixe `JHenTai-Next-<version>.dmg`, arraste para Aplicativos e permita em *Ajustes do Sistema → Privacidade e Segurança*, se solicitado.
- **Windows**: Baixe `JHenTai-Next_<version>_Windows.zip`, extraia e execute `jhentai.exe`.
- **Linux**: Baixe `JHenTai-Next-<version>-Linux-x64.deb` ou `JHenTai-Next-<version>-Linux-arm64.deb` e instale via `apt` / `dpkg` (`webkit2gtk-4.1` pode ser necessário).

> Se utilizar proxy, configure em **Configurações → Rede → Proxy**.

---

## Compilar a partir do Código-Fonte

1. Instale o [Flutter](https://docs.flutter.dev/get-started/install) (`3.50.x` para Desktop/iOS ou `3.47.x` para Android; Dart SDK `>=3.13.0 <4.0.0`).
2. Execute `flutter pub get`.
3. Compile ou execute para a plataforma desejada via `flutter run` / `flutter build` (builds de release para Android exigem sua própria keystore de assinatura).

Suporte CLI no Desktop: inicie com `-g <url>` ou `--gallery=<url>` para abrir diretamente uma galeria ou imagem única na inicialização (no macOS, execute o binário dentro de `jhentai.app/Contents/MacOS/`).

---

## Créditos & Licença

- **Projeto Original**: [jiangtian616/JHenTai](https://github.com/jiangtian616/JHenTai)
- **Créditos de Layout & Ecossistema**: [FEhViewer](https://github.com/honjow/FEhViewer), [EhPanda](https://github.com/tatsuz0u/EhPanda), [EhViewer](https://gitlab.com/NekoInverter/EhViewer), [EhTagTranslation](https://github.com/EhTagTranslation/Database) e todos os tradutores e colaboradores originais do JHenTai.
- **Licença**: [Apache License 2.0](LICENSE)
