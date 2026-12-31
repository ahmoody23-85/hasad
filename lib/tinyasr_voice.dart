// نموذج أولي داخلي: تفريغ صوت عربي على الجهاز بـTinyASR (Apache 2.0).
//
// قواعد ثابتة في هذا المسار:
// - الصوت لا يغادر الجهاز أبدًا؛ التسجيل والتفريغ محليان بالكامل.
// - النموذج العربي (~32 ميجا مع VAD) لا يُنزَّل إلا بموافقة صريحة من
//   المستخدم بعد بيان الحجم، ويُحذف من الإعدادات في أي وقت.
// - النص المفرَّغ يظهر قابلًا للتعديل ولا يُرسل تلقائيًا أبدًا (شرط أحمد).
// - لو المكتبة الأصلية libtinyasr.so غير موجودة في البناء أو فشل أي
//   خطوة، يرجع التطبيق لمسار خدمة صوت الجهاز الحالي برسالة واضحة.
//
// المكتبة الأصلية تُبنى في CI من مستودع TinyASR الرسمي (Rust + c-api،
// هدف aarch64-linux-android) وتوضع في jniLibs/arm64-v8a؛ انظر
// docs/tinyasr-prototype.md. من غيرها يظل هذا الملف آمنًا: كل استدعاء
// يفشل بهدوء إلى الاحتياطي ولا يعطّل التطبيق.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// أحجام التنزيل الرسمية المقاسة 2026-12-31 (بايت).
const int tinyAsrModelGzBytes = 31288180; // models/ar.tzf.gz
const int tinyAsrVadGzBytes = 1936861; // models/silero_vad.onnx.gz
const int tinyAsrDownloadBytes = tinyAsrModelGzBytes + tinyAsrVadGzBytes;

const String _hfBase =
    'https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models';

String tinyAsrSizeLabel([int bytes = tinyAsrDownloadBytes]) {
  final mb = bytes / (1024 * 1024);
  return '${mb.toStringAsFixed(0)} ميجا تقريبًا';
}

/// تحويل PCM16 أحادي 16kHz إلى float في [-1, 1] كما تطلب المكتبة.
Float32List pcm16ToFloat(Uint8List pcm) {
  final view = ByteData.sublistView(pcm);
  final count = pcm.length ~/ 2;
  final out = Float32List(count);
  for (var i = 0; i < count; i++) {
    out[i] = view.getInt16(i * 2, Endian.little) / 32768.0;
  }
  return out;
}

/// تجميع كلمات JSON الراجعة من tinyasr_file_next في نص واحد مقروء.
String joinTinyAsrWords(String jsonText) {
  final decoded = jsonDecode(jsonText);
  if (decoded is! List) return '';
  final parts = <String>[];
  for (final item in decoded) {
    if (item is Map) {
      final text = (item['text'] ?? '').toString().trim();
      if (text.isNotEmpty) parts.add(text);
    }
  }
  return parts
      .join(' ')
      .replaceAll(RegExp(r'\s+([،؟؛.!])'), r'$1')
      .trim();
}

class TinyAsrException implements Exception {
  final String message;
  const TinyAsrException(this.message);
  @override
  String toString() => message;
}

class TinyAsrDownloadCancelled implements Exception {
  const TinyAsrDownloadCancelled();
}

/// إدارة ملفات النموذج على الجهاز: تنزيل بموافقة، تخزين محلي، حذف.
class TinyAsrModelManager {
  bool _cancelRequested = false;

  Future<Directory> _dir() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/tinyasr');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> modelFile() async =>
      File('${(await _dir()).path}/ar.tzf');
  Future<File> vadFile() async =>
      File('${(await _dir()).path}/silero_vad.onnx');

  Future<bool> isReady() async {
    final model = await modelFile();
    final vad = await vadFile();
    return await model.exists() &&
        await model.length() > 10 * 1024 * 1024 &&
        await vad.exists() &&
        await vad.length() > 500 * 1024;
  }

  Future<int> storedBytes() async {
    var total = 0;
    for (final file in [await modelFile(), await vadFile()]) {
      if (await file.exists()) total += await file.length();
    }
    return total;
  }

  void cancelDownload() => _cancelRequested = true;

  /// تنزيل النموذج + VAD وفك ضغطهما. [onProgress] نسبة 0..1.
  /// لا يُستدعى إلا بعد موافقة صريحة وبيان الحجم في الواجهة.
  Future<void> download({void Function(double progress)? onProgress}) async {
    _cancelRequested = false;
    final dir = await _dir();
    var receivedTotal = 0;
    Future<void> fetch(String name, int expectedGz, String outName) async {
      final client = http.Client();
      final gzPart = File('${dir.path}/$name.part');
      final outPart = File('${dir.path}/$outName.part');
      try {
        final response = await client
            .send(http.Request('GET', Uri.parse('$_hfBase/$name')))
            .timeout(const Duration(minutes: 10));
        if (response.statusCode != 200) {
          throw TinyAsrException(
              'تعذر تنزيل نموذج الصوت (رمز ${response.statusCode}). جرّب على واي فاي.');
        }
        final sink = gzPart.openWrite();
        try {
          await for (final chunk in response.stream) {
            if (_cancelRequested) {
              throw const TinyAsrDownloadCancelled();
            }
            sink.add(chunk);
            receivedTotal += chunk.length;
            onProgress?.call(
                (receivedTotal / tinyAsrDownloadBytes).clamp(0.0, 1.0));
          }
        } finally {
          await sink.close();
        }
        if (await gzPart.length() < expectedGz ~/ 2) {
          throw const TinyAsrException(
              'التنزيل ناقص. اتأكد من النت وجرّب تاني.');
        }
        // فك الضغط محليًا؛ المكتبة تقرأ الملف غير المضغوط من القرص.
        await gzPart
            .openRead()
            .transform(gzip.decoder)
            .pipe(outPart.openWrite());
        final out = File('${dir.path}/$outName');
        if (await out.exists()) await out.delete();
        await outPart.rename(out.path);
      } finally {
        client.close();
        if (await gzPart.exists()) await gzPart.delete();
        if (await outPart.exists()) await outPart.delete();
      }
    }

    await fetch('ar.tzf.gz', tinyAsrModelGzBytes, 'ar.tzf');
    await fetch('silero_vad.onnx.gz', tinyAsrVadGzBytes, 'silero_vad.onnx');
    if (!await isReady()) {
      throw const TinyAsrException('النموذج نزل ناقص. جرّب التنزيل تاني.');
    }
  }

  Future<void> delete() async {
    final dir = await _dir();
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}

/// تسجيل ميكروفون خام 16kHz عبر قناة المنصة (AudioRecord في أندرويد).
/// الصوت يبقى في الذاكرة ولا يُحفظ ولا يُرفع.
class TinyAsrRecorder {
  static const _channel = MethodChannel('hasad/tinyasr_audio');
  bool recording = false;

  Future<void> start() async {
    final ok = await _channel.invokeMethod<bool>('start');
    if (ok != true) {
      throw const TinyAsrException(
          'اسمح لحصاد يستخدم الميكروفون. لو رفضت قبل كده، فعّله من إعدادات التطبيق.');
    }
    recording = true;
  }

  /// إيقاف وإرجاع PCM16. حد أقصى 30 ثانية يفرضه الجانب الأصلي.
  Future<Uint8List> stop() async {
    recording = false;
    final bytes = await _channel.invokeMethod<Uint8List>('stop');
    if (bytes == null || bytes.length < 16000) {
      throw const TinyAsrException('ما سمعتش كلام واضح. قرّب الموبايل واتكلم تاني.');
    }
    return bytes;
  }

  Future<void> cancel() async {
    recording = false;
    try {
      await _channel.invokeMethod<bool>('cancel');
    } catch (_) {}
  }
}

/// هل المكتبة الأصلية موجودة في هذا البناء؟
bool tinyAsrLibraryAvailable() {
  try {
    DynamicLibrary.open('libtinyasr.so');
    return true;
  } catch (_) {
    return false;
  }
}

/// تفريغ PCM على الجهاز في isolate منفصل حتى لا تعلّق الواجهة.
/// يرمي [TinyAsrException] برسالة عربية عند أي فشل؛ المتصل يرجع للاحتياطي.
Future<String> tinyAsrTranscribe(Uint8List pcm16) async {
  final manager = TinyAsrModelManager();
  if (!await manager.isReady()) {
    throw const TinyAsrException('نموذج الصوت مش جاهز على الجهاز.');
  }
  final modelPath = (await manager.modelFile()).path;
  final vadPath = (await manager.vadFile()).path;
  final samples = pcm16ToFloat(pcm16);
  final text = await Isolate.run(
      () => _transcribeSync(modelPath, vadPath, samples));
  if (text.trim().isEmpty) {
    throw const TinyAsrException('ما فهمتش الكلام. قرّب الموبايل واتكلم تاني.');
  }
  return text.trim();
}

// --- ربط FFI بالمكتبة الأصلية (include/tinyasr.h، إصدار API ‏10) ---

typedef _MallocC = Pointer<Void> Function(IntPtr);
typedef _FreeC = Void Function(Pointer<Void>);
typedef _LoadFileC = Pointer<Void> Function(
    Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, IntPtr);
typedef _SetThreadsC = Void Function(Pointer<Void>, Uint32);
typedef _FileNewC = Pointer<Void> Function(
    Pointer<Void>, Pointer<Uint8>, Uint32, Pointer<Uint8>, IntPtr);
typedef _FilePushC = Void Function(Pointer<Void>, Pointer<Float>, IntPtr);
typedef _FileVoidC = Void Function(Pointer<Void>);
typedef _FileNextC = Pointer<Uint8> Function(Pointer<Void>);

String _transcribeSync(String modelPath, String vadPath, Float32List samples) {
  final DynamicLibrary lib;
  try {
    lib = DynamicLibrary.open('libtinyasr.so');
  } catch (_) {
    throw const TinyAsrException(
        'مكتبة التفريغ مش موجودة في النسخة دي. هنستخدم خدمة صوت الجهاز.');
  }
  final process = DynamicLibrary.process();
  final malloc = process
      .lookupFunction<_MallocC, Pointer<Void> Function(int)>('malloc');
  final free =
      process.lookupFunction<_FreeC, void Function(Pointer<Void>)>('free');

  Pointer<Uint8> cString(String value) {
    final bytes = utf8.encode(value);
    final ptr = malloc(bytes.length + 1).cast<Uint8>();
    ptr.asTypedList(bytes.length + 1).setAll(0, [...bytes, 0]);
    return ptr;
  }

  String readCString(Pointer<Uint8> ptr) {
    if (ptr == nullptr) return '';
    final bytes = <int>[];
    var i = 0;
    while (ptr[i] != 0) {
      bytes.add(ptr[i]);
      i++;
    }
    return utf8.decode(bytes, allowMalformed: true);
  }

  final loadFile = lib.lookupFunction<_LoadFileC,
      Pointer<Void> Function(
          Pointer<Uint8>, Pointer<Uint8>, Pointer<Uint8>, int)>(
      'tinyasr_load_file');
  final setThreads = lib.lookupFunction<_SetThreadsC,
      void Function(Pointer<Void>, int)>('tinyasr_set_threads');
  final fileNew = lib.lookupFunction<_FileNewC,
      Pointer<Void> Function(Pointer<Void>, Pointer<Uint8>, int,
          Pointer<Uint8>, int)>('tinyasr_file_new');
  final filePush = lib.lookupFunction<_FilePushC,
      void Function(Pointer<Void>, Pointer<Float>, int)>('tinyasr_file_push');
  final fileFinish =
      lib.lookupFunction<_FileVoidC, void Function(Pointer<Void>)>(
          'tinyasr_file_finish');
  final fileNext = lib.lookupFunction<_FileNextC, Pointer<Uint8> Function(Pointer<Void>)>(
      'tinyasr_file_next');
  final fileFree =
      lib.lookupFunction<_FileVoidC, void Function(Pointer<Void>)>(
          'tinyasr_file_free');
  final modelsFree =
      lib.lookupFunction<_FileVoidC, void Function(Pointer<Void>)>(
          'tinyasr_free');

  final err = malloc(512).cast<Uint8>();
  final modelC = cString(modelPath);
  final vadC = cString(vadPath);
  final langC = cString('ar');
  Pointer<Void> models = nullptr;
  Pointer<Void> file = nullptr;
  Pointer<Float> pcmPtr = nullptr;
  try {
    models = loadFile(modelC, vadC, err, 512);
    if (models == nullptr) {
      throw TinyAsrException(
          'تعذر تحميل نموذج الصوت: ${readCString(err)}');
    }
    // خيطان: توازن سرعة/حرارة على هواتف متوسطة؛ يُقاس على OPPO A58.
    setThreads(models, 2);
    file = fileNew(models, langC, 4, err, 512);
    if (file == nullptr) {
      throw TinyAsrException('تعذر بدء التفريغ: ${readCString(err)}');
    }
    pcmPtr = malloc(samples.length * 4).cast<Float>();
    pcmPtr.asTypedList(samples.length).setAll(0, samples);
    // دفع الصوت على دفعات ثانية واحدة كما في واجهة الملفات.
    const chunk = 16000;
    for (var offset = 0; offset < samples.length; offset += chunk) {
      final count = (samples.length - offset).clamp(0, chunk);
      filePush(file, pcmPtr + offset, count);
    }
    fileFinish(file);
    final pieces = <String>[];
    while (true) {
      final next = fileNext(file);
      if (next == nullptr) break;
      final piece = joinTinyAsrWords(readCString(next));
      if (piece.isNotEmpty) pieces.add(piece);
    }
    return pieces.join(' ').trim();
  } finally {
    if (file != nullptr) fileFree(file);
    if (models != nullptr) modelsFree(models);
    if (pcmPtr != nullptr) free(pcmPtr.cast<Void>());
    free(err.cast<Void>());
    free(modelC.cast<Void>());
    free(vadC.cast<Void>());
    free(langC.cast<Void>());
  }
}
