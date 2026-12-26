package top.jtmonster.jhentai

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.KeyEvent
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.EventChannel.EventSink
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors

class MainActivity : FlutterFragmentActivity() {
    private var interceptVolumeEvent = false
    private lateinit var volumeMethodChannel: MethodChannel
    private var audioDecoderChannel: MethodChannel? = null
    private val audioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        GeneratedPluginRegistrant.registerWith(flutterEngine)

        volumeMethodChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "top.jtmonster.jhentai.volume.event.intercept"
        )

        LanHost.attach(this, flutterEngine.dartExecutor.binaryMessenger)

        audioDecoderChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "jhentai/native_audio_decoder"
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method != "decodePcm16k") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val path = call.argument<String>("path")
                if (path.isNullOrEmpty()) {
                    result.error("INVALID_ARGUMENT", "Missing audio path", null)
                    return@setMethodCallHandler
                }
                val maxSeconds = call.argument<Double>("maxSeconds") ?: 30.0
                val maxSamples = (maxSeconds * 16000.0).toInt().coerceAtLeast(1)
                audioExecutor.execute {
                    try {
                        val pcm = decodeAudioToPcm16k(path, maxSamples)
                        mainHandler.post { result.success(pcm) }
                    } catch (e: Throwable) {
                        mainHandler.post { result.error("DECODE_FAILED", e.message, null) }
                    }
                }
            }
        }

        volumeMethodChannel.setMethodCallHandler { call, result ->
            if (call.method == "set") {
                val value = call.arguments<Boolean>()
                if (value != null) {
                    interceptVolumeEvent = value
                }
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        WindowCompat.setDecorFitsSystemWindows(getWindow(), false)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // Disable the Android splash screen fade out animation to avoid
            // a flicker before the similar frame is drawn in Flutter.
            splashScreen.setOnExitAnimationListener { splashScreenView -> splashScreenView.remove() }
        }

        super.onCreate(savedInstanceState)
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if (interceptVolumeEvent && (keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)) {
            volumeMethodChannel.invokeMethod(
                "event",
                if (keyCode == KeyEvent.KEYCODE_VOLUME_UP) 1 else -1
            )
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent?): Boolean {
        if (interceptVolumeEvent && (keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)) {
            return true
        }
        return super.onKeyUp(keyCode, event)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        LanHost.onRequestPermissionsResult(this, requestCode, grantResults)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        LanHost.detach(this)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        volumeMethodChannel.setMethodCallHandler(null)
        audioDecoderChannel?.setMethodCallHandler(null)
        audioExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun decodeAudioToPcm16k(path: String, maxSamples: Int): FloatArray {
        val extractor = MediaExtractor()
        extractor.setDataSource(path)
        var trackIndex = -1
        var format: MediaFormat? = null
        for (i in 0 until extractor.trackCount) {
            val f = extractor.getTrackFormat(i)
            val mime = f.getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith("audio/")) {
                trackIndex = i
                format = f
                break
            }
        }
        if (trackIndex < 0 || format == null) {
            extractor.release()
            throw IllegalStateException("No audio track found in $path")
        }
        val mime = format.getString(MediaFormat.KEY_MIME)!!
        extractor.selectTrack(trackIndex)
        val codec = MediaCodec.createDecoderByType(mime)
        codec.configure(format, null, null, 0)
        codec.start()

        var sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        val monoChunkList = ArrayList<FloatArray>()
        var totalMono = 0
        val maxSrcSamples = (maxSamples.toLong() * sampleRate / 16000L).toInt().coerceAtLeast(maxSamples)
        val info = MediaCodec.BufferInfo()
        var inputDone = false
        var outputDone = false

        try {
            while (!outputDone && totalMono < maxSrcSamples) {
                if (!inputDone) {
                    val inIdx = codec.dequeueInputBuffer(10_000)
                    if (inIdx >= 0) {
                        val inBuf = codec.getInputBuffer(inIdx)!!
                        val sampleSize = extractor.readSampleData(inBuf, 0)
                        if (sampleSize < 0) {
                            codec.queueInputBuffer(inIdx, 0, 0, 0L, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(inIdx, 0, sampleSize, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                val outIdx = codec.dequeueOutputBuffer(info, 10_000)
                if (outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    val outFmt = codec.outputFormat
                    sampleRate = outFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    channels = outFmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                } else if (outIdx >= 0) {
                    if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                        outputDone = true
                    }
                    val outBuf = codec.getOutputBuffer(outIdx)
                    if (outBuf != null && info.size > 0) {
                        outBuf.position(info.offset)
                        outBuf.limit(info.offset + info.size)
                        val shortBuf = outBuf.order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                        val count = shortBuf.remaining()
                        val frames = count / channels.coerceAtLeast(1)
                        if (frames > 0) {
                            val mono = FloatArray(frames)
                            val ch = channels.coerceAtLeast(1)
                            for (f in 0 until frames) {
                                var sum = 0f
                                for (c in 0 until ch) {
                                    sum += shortBuf.get(f * ch + c) / 32768f
                                }
                                mono[f] = sum / ch
                            }
                            monoChunkList.add(mono)
                            totalMono += frames
                        }
                    }
                    codec.releaseOutputBuffer(outIdx, false)
                }
            }
        } finally {
            try { codec.stop() } catch (_: Throwable) {}
            try { codec.release() } catch (_: Throwable) {}
            try { extractor.release() } catch (_: Throwable) {}
        }

        if (totalMono == 0) {
            return FloatArray(0)
        }
        val monoAll = FloatArray(totalMono)
        var offset = 0
        for (chunk in monoChunkList) {
            System.arraycopy(chunk, 0, monoAll, offset, chunk.size)
            offset += chunk.size
        }
        if (sampleRate == 16000) {
            return if (monoAll.size <= maxSamples) monoAll else monoAll.copyOf(maxSamples)
        }
        val outLen = ((monoAll.size.toLong() * 16000L) / sampleRate).toInt().coerceIn(1, maxSamples)
        val out = FloatArray(outLen)
        val ratio = sampleRate.toDouble() / 16000.0
        for (i in 0 until outLen) {
            val pos = i * ratio
            val idx = pos.toInt()
            val frac = (pos - idx).toFloat()
            val s0 = monoAll[idx.coerceAtMost(monoAll.size - 1)]
            val s1 = monoAll[(idx + 1).coerceAtMost(monoAll.size - 1)]
            out[i] = s0 + (s1 - s0) * frac
        }
        return out
    }
}
