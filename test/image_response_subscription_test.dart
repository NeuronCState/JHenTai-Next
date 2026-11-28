import 'dart:async';
import 'dart:io';

import 'package:extended_image_library/extended_image_library.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

// abort deliberately does nothing: these tests require explicit stream
// cancellation even once the request has already delivered its response.
class _PassiveRequest implements HttpClientRequest {
  _PassiveRequest(this.response);
  final Future<HttpClientResponse> response;
  final Completer<void> started = Completer<void>();

  @override
  Future<HttpClientResponse> close() {
    started.complete();
    return response;
  }

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PassiveClient implements HttpClient {
  _PassiveClient(this.request);
  final HttpClientRequest request;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async => request;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ControlledResponse extends StreamView<List<int>>
    implements HttpClientResponse {
  _ControlledResponse(super.stream);

  @override
  int get statusCode => HttpStatus.ok;
  @override
  int get contentLength => -1;
  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  tearDown(() => debugNetworkImageHttpClientProvider = null);

  ExtendedNetworkImageProvider provider({CancellationToken? token}) =>
      ExtendedNetworkImageProvider(
        'https://subscription.example/image',
        cache: false,
        retries: 0,
        printError: false,
        cancelToken: token,
        timeLimit: const Duration(milliseconds: 30),
      );

  test(
    'idle timeout cancels body subscription even when abort is ineffective',
    () async {
      int cancellations = 0;
      final StreamController<List<int>> body = StreamController<List<int>>(
        onCancel: () => cancellations++,
      );
      final _PassiveRequest request = _PassiveRequest(
        Future<HttpClientResponse>.value(_ControlledResponse(body.stream)),
      );
      debugNetworkImageHttpClientProvider = () => _PassiveClient(request);
      expect(await provider().getNetworkImageData(), isNull);
      expect(cancellations, 1);
      await body.close();
    },
  );

  test('caller cancellation explicitly cancels a body after headers', () async {
    int cancellations = 0;
    final Completer<void> listened = Completer<void>();
    final StreamController<List<int>> body = StreamController<List<int>>(
      onListen: listened.complete,
      onCancel: () => cancellations++,
    );
    final _PassiveRequest request = _PassiveRequest(
      Future<HttpClientResponse>.value(_ControlledResponse(body.stream)),
    );
    debugNetworkImageHttpClientProvider = () => _PassiveClient(request);
    final CancellationToken token = CancellationToken();
    final result = provider(token: token).getNetworkImageData();
    final failure = expectLater(result, throwsA(isA<StateError>()));
    await listened.future;
    token.cancel();
    await failure;
    expect(cancellations, 1);
    await body.close();
  });

  test(
    'a response delivered after cancellation is immediately detached',
    () async {
      int cancellations = 0;
      final StreamController<List<int>> body = StreamController<List<int>>(
        onCancel: () => cancellations++,
      );
      final Completer<HttpClientResponse> response =
          Completer<HttpClientResponse>();
      final _PassiveRequest request = _PassiveRequest(response.future);
      debugNetworkImageHttpClientProvider = () => _PassiveClient(request);
      final CancellationToken token = CancellationToken();
      final result = provider(token: token).getNetworkImageData();
      final failure = expectLater(result, throwsA(isA<StateError>()));
      await request.started.future;
      token.cancel();
      await failure;
      response.complete(_ControlledResponse(body.stream));
      await Future<void>.delayed(Duration.zero);
      expect(cancellations, 1);
      await body.close();
    },
  );
}
