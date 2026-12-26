import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _green = Color(0xFF1B5E20);
const _deepGreen = Color(0xFF0D3B16);
const _gold = Color(0xFFD4AF37);
const _muted = Color(0xFF526158);

typedef QueueSyncCallback = Future<void> Function(
  String kind,
  Map<String, dynamic> payload,
);

String _cleanText(Object? value, {int maxLength = 4000}) {
  final text = value?.toString().trim() ?? '';
  if (text.length <= maxLength) return text;
  return text.substring(0, maxLength).trim();
}

double? parseConfidenceValue(Object? value) {
  if (value is num) {
    var number = value.toDouble();
    if (number > 0 && number <= 1) number *= 100;
    return number.clamp(0, 100).toDouble();
  }
  final normalized = value
      ?.toString()
      .replaceAll('٪', '%')
      .replaceAll('%', '')
      .replaceAll('٫', '.')
      .trim();
  if (normalized == null || normalized.isEmpty) return null;
  final parsed = double.tryParse(normalized);
  if (parsed == null) return null;
  return (parsed > 0 && parsed <= 1 ? parsed * 100 : parsed)
      .clamp(0, 100)
      .toDouble();
}

class ScanAlternative {
  const ScanAlternative({
    required this.name,
    required this.confidence,
    this.reason = '',
    this.distinguishingCheck = '',
  });

  final String name;
  final int confidence;
  final String reason;
  final String distinguishingCheck;

  Map<String, dynamic> toJson() => {
        'disease_name': name,
        'confidence': confidence,
        'reason': reason,
        'distinguishing_check': distinguishingCheck,
      };

  factory ScanAlternative.fromJson(Map<String, dynamic> json) {
    return ScanAlternative(
      name: _cleanText(
        json['disease_name'] ?? json['name'] ?? json['diagnosis'],
        maxLength: 160,
      ),
      confidence: (parseConfidenceValue(json['confidence']) ?? 0).round(),
      reason: _cleanText(json['reason'], maxLength: 500),
      distinguishingCheck: _cleanText(
        json['distinguishing_check'] ?? json['check'],
        maxLength: 500,
      ),
    );
  }
}

/// ينظّف الاحتمالات البديلة القادمة من النموذج دون اختراع بدائل جديدة.
///
/// لا يعرض التطبيق احتمالًا لم يرجع من خدمة الفحص، ويزيل التكرار والاسم
/// الأساسي نفسه، ثم يرتّب أقرب احتمالين فقط.
List<ScanAlternative> normalizeScanAlternatives(
  Object? raw, {
  required String primaryName,
  required int primaryConfidence,
}) {
  final candidates = <ScanAlternative>[];
  void addCandidate(Object? item) {
    if (item is Map) {
      final map = item.map((key, value) => MapEntry(key.toString(), value));
      final alternative = ScanAlternative.fromJson(map);
      if (alternative.name.isNotEmpty) candidates.add(alternative);
    } else if (item != null) {
      final name = _cleanText(item, maxLength: 160);
      if (name.isNotEmpty) {
        candidates.add(ScanAlternative(name: name, confidence: 0));
      }
    }
  }

  if (raw is List) {
    for (final item in raw) {
      addCandidate(item);
    }
  } else if (raw is Map) {
    addCandidate(raw);
  } else if (raw is String && raw.trim().isNotEmpty) {
    for (final item in raw.split(RegExp(r'\n|؛|;'))) {
      addCandidate(item);
    }
  }

  final seen = <String>{primaryName.trim().toLowerCase()};
  final unique = <ScanAlternative>[];
  for (final candidate in candidates) {
    final key = candidate.name.trim().toLowerCase();
    if (key.isEmpty || !seen.add(key)) continue;
    unique.add(
      ScanAlternative(
        name: candidate.name,
        // لا نجعل بديلًا يبدو أكثر يقينًا من التشخيص الأساسي لمجرد اختلاف
        // صياغة النموذج؛ عند التعادل نطلب صورة أوضح في الواجهة.
        confidence: math.min(candidate.confidence, primaryConfidence),
        reason: candidate.reason,
        distinguishingCheck: candidate.distinguishingCheck,
      ),
    );
  }
  unique.sort((a, b) => b.confidence.compareTo(a.confidence));
  return unique.take(2).toList();
}

bool scanNeedsClearerPhoto({
  required int confidence,
  required List<ScanAlternative> alternatives,
}) {
  if (confidence < 70) return true;
  if (alternatives.isEmpty) return false;
  return confidence - alternatives.first.confidence <= 12;
}

/// يحذف الأسرار وبيانات الاتصال من أي payload قبل حفظه في طابور المزامنة.
dynamic sanitizeSensitivePayload(dynamic value) {
  final sensitive = RegExp(
    r'(password|passwd|secret|token|api[_-]?key|authorization|service[_-]?role|refresh[_-]?token|access[_-]?token|phone|mobile|email)',
    caseSensitive: false,
  );
  if (value is Map) {
    final result = <String, dynamic>{};
    for (final entry in value.entries) {
      final key = entry.key.toString();
      if (sensitive.hasMatch(key)) continue;
      result[key] = sanitizeSensitivePayload(entry.value);
    }
    return result;
  }
  if (value is List) {
    return value.map(sanitizeSensitivePayload).toList();
  }
  if (value is String && value.length > 8000) {
    return value.substring(0, 8000);
  }
  return value;
}

Duration syncBackoff(int attempts) {
  final safeAttempts = attempts.clamp(0, 8);
  final minutes = math.min(360, math.pow(2, safeAttempts).toInt() * 2);
  return Duration(minutes: minutes);
}

List<Map<String, dynamic>> dedupeSyncQueue(
  Iterable<Map<String, dynamic>> items,
) {
  final byId = <String, Map<String, dynamic>>{};
  final withoutId = <Map<String, dynamic>>[];
  for (final item in items) {
    final id = item['client_event_id']?.toString().trim() ?? '';
    if (id.isEmpty) {
      withoutId.add(item);
    } else {
      byId[id] = item;
    }
  }
  final result = [...byId.values, ...withoutId];
  result.sort((a, b) {
    final aDate = DateTime.tryParse(a['created_at']?.toString() ?? '');
    final bDate = DateTime.tryParse(b['created_at']?.toString() ?? '');
    if (aDate == null && bDate == null) return 0;
    if (aDate == null) return -1;
    if (bDate == null) return 1;
    return aDate.compareTo(bDate);
  });
  return result;
}

class PendingScanJob {
  const PendingScanJob({
    required this.id,
    required this.imagePath,
    required this.note,
    required this.createdAt,
    this.attempts = 0,
    this.lastError = '',
    this.nextRetryAt,
  });

  final String id;
  final String imagePath;
  final String note;
  final DateTime createdAt;
  final int attempts;
  final String lastError;
  final DateTime? nextRetryAt;

  PendingScanJob copyWith({
    int? attempts,
    String? lastError,
    DateTime? nextRetryAt,
  }) {
    return PendingScanJob(
      id: id,
      imagePath: imagePath,
      note: note,
      createdAt: createdAt,
      attempts: attempts ?? this.attempts,
      lastError: lastError ?? this.lastError,
      nextRetryAt: nextRetryAt ?? this.nextRetryAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'image_path': imagePath,
        'note': note,
        'created_at': createdAt.toIso8601String(),
        'attempts': attempts,
        'last_error': lastError,
        'next_retry_at': nextRetryAt?.toIso8601String(),
      };

  factory PendingScanJob.fromJson(Map<String, dynamic> json) {
    return PendingScanJob(
      id: _cleanText(json['id'], maxLength: 128),
      imagePath: _cleanText(json['image_path'], maxLength: 2048),
      note: _cleanText(json['note'], maxLength: 2000),
      createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ??
          DateTime.now(),
      attempts: (json['attempts'] as num?)?.toInt() ?? 0,
      lastError: _cleanText(json['last_error'], maxLength: 500),
      nextRetryAt: DateTime.tryParse(json['next_retry_at']?.toString() ?? ''),
    );
  }
}

/// طابور فحص مؤجل محلي. الصورة تُنسخ إلى مساحة التطبيق الخاصة، ولا تُرفع
/// إلى أي خادم قبل أن يضغط المستخدم إعادة المحاولة أو يفتح شاشة الفحص.
class PendingScanStore {
  PendingScanStore({Directory? baseDirectory}) : _baseDirectory = baseDirectory;

  static const _key = 'pending_plant_scans_v1';
  static const maxJobs = 5;
  static const maxImageBytes = 8 * 1024 * 1024;
  final Directory? _baseDirectory;

  Future<Directory> _directory() async {
    final base = _baseDirectory ?? await getApplicationDocumentsDirectory();
    final directory = Directory('${base.path}/pending_scans');
    if (!await directory.exists()) {
      await directory.create(recursive: true);
    }
    return directory;
  }

  Future<List<PendingScanJob>> load({bool prune = true}) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_key) ?? const [];
    final jobs = <PendingScanJob>[];
    for (final item in raw) {
      try {
        final decoded = jsonDecode(item);
        if (decoded is Map<String, dynamic>) {
          final job = PendingScanJob.fromJson(decoded);
          if (job.id.isNotEmpty && job.imagePath.isNotEmpty) jobs.add(job);
        }
      } catch (_) {
        // عنصر تالف واحد لا يعطّل بقية الطابور.
      }
    }
    if (!prune) return jobs;
    final cutoff = DateTime.now().subtract(const Duration(days: 30));
    final kept = <PendingScanJob>[];
    for (final job in jobs) {
      final file = File(job.imagePath);
      if (job.createdAt.isBefore(cutoff) || !await file.exists()) {
        if (await file.exists()) await file.delete();
      } else {
        kept.add(job);
      }
    }
    if (kept.length != jobs.length) await _save(kept);
    return kept;
  }

  Future<void> _save(List<PendingScanJob> jobs) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _key,
      jobs.take(maxJobs).map((job) => jsonEncode(job.toJson())).toList(),
    );
  }

  Future<PendingScanJob> enqueue(File image, {String note = ''}) async {
    if (!await image.exists()) {
      throw const FileSystemException('الصورة غير موجودة على الجهاز.');
    }
    final bytes = await image.length();
    if (bytes <= 0 || bytes > maxImageBytes) {
      throw const FileSystemException(
        'حجم الصورة غير مناسب للحفظ المؤجل. صوّرها بحجم أصغر.',
      );
    }
    final jobs = await load();
    if (jobs.length >= maxJobs) {
      throw const FileSystemException(
        'طابور الفحص المؤجل ممتلئ. أعد محاولة صورة محفوظة أو احذفها أولًا.',
      );
    }
    final id =
        '${DateTime.now().microsecondsSinceEpoch}-${image.path.hashCode.abs()}';
    final directory = await _directory();
    final extension = image.path.toLowerCase().endsWith('.png')
        ? 'png'
        : image.path.toLowerCase().endsWith('.webp')
            ? 'webp'
            : 'jpg';
    final copied = await image.copy('${directory.path}/$id.$extension');
    final job = PendingScanJob(
      id: id,
      imagePath: copied.path,
      note: _cleanText(note, maxLength: 2000),
      createdAt: DateTime.now(),
    );
    await _save([job, ...jobs]);
    return job;
  }

  Future<void> update(PendingScanJob job) async {
    final jobs = await load(prune: false);
    await _save([
      for (final item in jobs) item.id == job.id ? job : item,
    ]);
  }

  Future<void> remove(String id, {bool deleteImage = true}) async {
    final jobs = await load(prune: false);
    for (final job in jobs.where((item) => item.id == id)) {
      final file = File(job.imagePath);
      if (deleteImage && await file.exists()) await file.delete();
    }
    await _save(jobs.where((job) => job.id != id).toList());
  }

  Future<void> clear() async {
    final jobs = await load(prune: false);
    for (final job in jobs) {
      final file = File(job.imagePath);
      if (await file.exists()) await file.delete();
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}

class LocalAccountDeletionRequest {
  const LocalAccountDeletionRequest({
    required this.id,
    required this.ownerId,
    required this.requestedAt,
    required this.status,
    this.lastError = '',
  });

  final String id;
  final String ownerId;
  final DateTime requestedAt;
  final String status;
  final String lastError;

  Map<String, dynamic> toJson() => {
        'id': id,
        'owner_id': ownerId,
        'requested_at': requestedAt.toIso8601String(),
        'status': status,
        'last_error': lastError,
      };

  factory LocalAccountDeletionRequest.fromJson(Map<String, dynamic> json) {
    return LocalAccountDeletionRequest(
      id: _cleanText(json['id'], maxLength: 128),
      ownerId: _cleanText(json['owner_id'], maxLength: 128),
      requestedAt: DateTime.tryParse(json['requested_at']?.toString() ?? '') ??
          DateTime.now(),
      status: _cleanText(json['status'], maxLength: 40),
      lastError: _cleanText(json['last_error'], maxLength: 500),
    );
  }
}

class AccountDeletionQueue {
  static const key = 'account_deletion_queue_local_v1';

  Future<LocalAccountDeletionRequest?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return LocalAccountDeletionRequest.fromJson(decoded);
      }
    } catch (_) {}
    return null;
  }

  Future<LocalAccountDeletionRequest> enqueue({
    required String ownerId,
    String lastError = '',
  }) async {
    final existing = await load();
    if (existing != null && existing.status != 'completed') return existing;
    final request = LocalAccountDeletionRequest(
      id: '${DateTime.now().microsecondsSinceEpoch}-delete',
      ownerId: ownerId,
      requestedAt: DateTime.now(),
      status: 'pending_local',
      lastError: _cleanText(lastError, maxLength: 500),
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, jsonEncode(request.toJson()));
    return request;
  }

  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(key);
  }
}

class CommunityModerationResult {
  const CommunityModerationResult(this.reasons);
  final List<String> reasons;
  bool get needsEdit => reasons.isNotEmpty;
  String get status => needsEdit ? 'needs_edit' : 'pending_review';
}

CommunityModerationResult moderateCommunityText(String title, String body) {
  final text = '$title\n$body'.trim();
  final reasons = <String>[];
  if (title.trim().length < 8) reasons.add('عنوان السؤال قصير جدًا.');
  if (body.trim().length < 25) {
    reasons.add('اشرح المشكلة ومتى ظهرت وما الذي جرّبته.');
  }
  if (RegExp(r'(\+?20)?01[0-9]{9}').hasMatch(text.replaceAll(' ', ''))) {
    reasons.add('احذف رقم الموبايل؛ التواصل يكون داخل التطبيق بعد تفعيله.');
  }
  if (RegExp(r'[\w.+-]+@[\w-]+\.[\w.-]+').hasMatch(text)) {
    reasons.add('احذف البريد الإلكتروني من السؤال.');
  }
  if (RegExp(r'https?://|www\.', caseSensitive: false).hasMatch(text)) {
    reasons.add('احذف الروابط الخارجية حتى يراجعها المشرف.');
  }
  if (RegExp(r'\d+\s*(مل|سم3|سم³|جرام|جم|لتر)\s*(/|لكل|في)').hasMatch(text)) {
    reasons.add(
      'لا تنشر جرعة مبيد محددة؛ اكتب اسم المادة فقط واترك الجرعة لمهندس موثّق وبطاقة العبوة.',
    );
  }
  if (RegExp(r'(.)\1{9,}').hasMatch(text)) {
    reasons.add('النص فيه تكرار طويل؛ اكتبه بصورة واضحة.');
  }
  return CommunityModerationResult(reasons);
}

class CommunityQuestion {
  const CommunityQuestion({
    required this.id,
    required this.title,
    required this.body,
    required this.category,
    required this.crop,
    required this.center,
    required this.createdAt,
    required this.status,
    this.imagePath = '',
    this.localAnswers = const [],
    this.reported = false,
    this.resolved = false,
  });

  final String id;
  final String title;
  final String body;
  final String category;
  final String crop;
  final String center;
  final DateTime createdAt;
  final String status;
  final String imagePath;
  final List<String> localAnswers;
  final bool reported;
  final bool resolved;

  CommunityQuestion copyWith({
    String? status,
    List<String>? localAnswers,
    bool? reported,
    bool? resolved,
  }) {
    return CommunityQuestion(
      id: id,
      title: title,
      body: body,
      category: category,
      crop: crop,
      center: center,
      createdAt: createdAt,
      status: status ?? this.status,
      imagePath: imagePath,
      localAnswers: localAnswers ?? this.localAnswers,
      reported: reported ?? this.reported,
      resolved: resolved ?? this.resolved,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'body': body,
        'category': category,
        'crop': crop,
        'center': center,
        'created_at': createdAt.toIso8601String(),
        'status': status,
        'image_path': imagePath,
        'local_answers': localAnswers,
        'reported': reported,
        'resolved': resolved,
      };

  factory CommunityQuestion.fromJson(Map<String, dynamic> json) {
    return CommunityQuestion(
      id: _cleanText(json['id'], maxLength: 128),
      title: _cleanText(json['title'], maxLength: 180),
      body: _cleanText(json['body'], maxLength: 4000),
      category: _cleanText(json['category'], maxLength: 80),
      crop: _cleanText(json['crop'], maxLength: 120),
      center: _cleanText(json['center'], maxLength: 120),
      createdAt: DateTime.tryParse(json['created_at']?.toString() ?? '') ??
          DateTime.now(),
      status: _cleanText(json['status'], maxLength: 40),
      imagePath: _cleanText(json['image_path'], maxLength: 2048),
      localAnswers: (json['local_answers'] as List? ?? const [])
          .map((item) => _cleanText(item, maxLength: 2000))
          .where((item) => item.isNotEmpty)
          .toList(),
      reported: json['reported'] == true,
      resolved: json['resolved'] == true,
    );
  }
}

class CommunityStore {
  static const _key = 'community_questions_local_v1';

  Future<List<CommunityQuestion>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final result = <CommunityQuestion>[];
    for (final raw in prefs.getStringList(_key) ?? const []) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final question = CommunityQuestion.fromJson(decoded);
          if (question.id.isNotEmpty) result.add(question);
        }
      } catch (_) {}
    }
    return result;
  }

  Future<void> save(List<CommunityQuestion> questions) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _key,
      questions.take(100).map((item) => jsonEncode(item.toJson())).toList(),
    );
  }

  Future<void> clear() async {
    final questions = await load();
    for (final question in questions) {
      if (question.imagePath.isEmpty) continue;
      final file = File(question.imagePath);
      if (await file.exists()) await file.delete();
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}

class CommunityPage extends StatefulWidget {
  const CommunityPage({super.key, this.onQueueSync});

  final QueueSyncCallback? onQueueSync;

  @override
  State<CommunityPage> createState() => _CommunityPageState();
}

class _CommunityPageState extends State<CommunityPage> {
  final _store = CommunityStore();
  final _title = TextEditingController();
  final _body = TextEditingController();
  final _crop = TextEditingController();
  final _center = TextEditingController();
  final _search = TextEditingController();
  String _category = 'أمراض وآفات';
  File? _image;
  List<CommunityQuestion> _questions = [];
  String? _message;

  static const _categories = [
    'أمراض وآفات',
    'ري وتسميد',
    'تربة وبذور',
    'حصاد وتسويق',
    'معدات',
    'أخرى',
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    _crop.dispose();
    _center.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final questions = await _store.load();
    if (mounted) setState(() => _questions = questions);
  }

  Future<void> _pickImage() async {
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      imageQuality: 82,
      maxWidth: 1600,
    );
    if (picked != null && mounted) {
      setState(() => _image = File(picked.path));
    }
  }

  Future<String> _copyImage(File? image, String id) async {
    if (image == null || !await image.exists()) return '';
    final base = await getApplicationDocumentsDirectory();
    final directory = Directory('${base.path}/community_drafts');
    if (!await directory.exists()) await directory.create(recursive: true);
    final extension = image.path.toLowerCase().endsWith('.png') ? 'png' : 'jpg';
    final copied = await image.copy('${directory.path}/$id.$extension');
    return copied.path;
  }

  Future<void> _saveQuestion() async {
    final moderation = moderateCommunityText(_title.text, _body.text);
    final id = '${DateTime.now().microsecondsSinceEpoch}-question';
    final imagePath = await _copyImage(_image, id);
    final question = CommunityQuestion(
      id: id,
      title: _cleanText(_title.text, maxLength: 180),
      body: _cleanText(_body.text, maxLength: 4000),
      category: _category,
      crop: _cleanText(_crop.text, maxLength: 120),
      center: _cleanText(_center.text, maxLength: 120),
      createdAt: DateTime.now(),
      status: moderation.status,
      imagePath: imagePath,
    );
    final updated = [question, ..._questions];
    await _store.save(updated);
    if (widget.onQueueSync != null && !moderation.needsEdit) {
      await widget.onQueueSync!('community_question', {
        'client_id': question.id,
        'title': question.title,
        'body': question.body,
        'category': question.category,
        'crop': question.crop,
        'center': question.center,
        'status': 'pending_review',
      });
    }
    if (!mounted) return;
    setState(() {
      _questions = updated;
      _message = moderation.needsEdit
          ? 'اتحفظ السؤال على جهازك، لكنه محتاج تعديل قبل النشر:\n${moderation.reasons.join('\n')}'
          : 'اتحفظ السؤال بانتظار مراجعة المشرف. لن يظهر لمزارعين آخرين قبل تفعيل الخادم واعتماده.';
      _title.clear();
      _body.clear();
      _crop.clear();
      _center.clear();
      _image = null;
    });
  }

  Future<void> _updateQuestion(CommunityQuestion question) async {
    final updated = [
      for (final item in _questions) item.id == question.id ? question : item,
    ];
    await _store.save(updated);
    if (mounted) setState(() => _questions = updated);
  }

  Future<void> _addLocalAnswer(CommunityQuestion question) async {
    final controller = TextEditingController();
    final answer = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('ملاحظة أو رد محلي'),
        content: TextField(
          controller: controller,
          minLines: 3,
          maxLines: 6,
          decoration: const InputDecoration(
            hintText: 'اكتب ما جرّبته أو ما قاله مهندس زراعي...',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (answer == null || answer.trim().isEmpty) return;
    final moderation = moderateCommunityText('رد محلي مناسب', answer);
    if (moderation.needsEdit) {
      if (mounted) {
        setState(() => _message = moderation.reasons.join('\n'));
      }
      return;
    }
    await _updateQuestion(
      question.copyWith(
        localAnswers: [...question.localAnswers, _cleanText(answer)],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.text.trim();
    final visible = _questions.where((question) {
      if (query.isEmpty) return true;
      return '${question.title} ${question.body} ${question.crop} ${question.category}'
          .contains(query);
    }).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('مجتمع المزارعين والخبراء')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          const Card(
            color: Color(0xFFEAF5EA),
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'الأسئلة هنا محفوظة على جهازك وبانتظار الإشراف. لا توجد ردود خبراء وهمية، ولن تُنشر الأسئلة لمزارعين آخرين قبل تفعيل الخادم وتوثيق المهندسين واعتماد المشرف.',
                style: TextStyle(height: 1.65, fontWeight: FontWeight.w800),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'اسأل سؤالًا واضحًا',
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('community_title'),
                    controller: _title,
                    decoration: const InputDecoration(
                      labelText: 'عنوان السؤال',
                      hintText: 'مثال: اصفرار أوراق الطماطم بعد الري',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const Key('community_body'),
                    controller: _body,
                    minLines: 3,
                    maxLines: 6,
                    decoration: const InputDecoration(
                      labelText: 'اشرح المشكلة',
                      hintText:
                          'متى ظهرت؟ ما شكل الإصابة؟ ما الذي جرّبته؟ دون رقم موبايل أو جرعة مبيد.',
                    ),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: _category,
                    decoration: const InputDecoration(labelText: 'التصنيف'),
                    items: [
                      for (final item in _categories)
                        DropdownMenuItem(value: item, child: Text(item)),
                    ],
                    onChanged: (value) =>
                        setState(() => _category = value ?? _category),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _crop,
                          decoration:
                              const InputDecoration(labelText: 'المحصول'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _center,
                          decoration: const InputDecoration(
                            labelText: 'المركز فقط',
                            hintText: 'دون عنوان تفصيلي',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (_image != null) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(12),
                      child: Image.file(
                        _image!,
                        height: 180,
                        width: double.infinity,
                        fit: BoxFit.cover,
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _pickImage,
                        icon: const Icon(Icons.photo_library_outlined),
                        label: const Text('إضافة صورة'),
                      ),
                      FilledButton.icon(
                        key: const Key('community_save'),
                        onPressed: _saveQuestion,
                        icon: const Icon(Icons.save_outlined),
                        label: const Text('حفظ للمراجعة'),
                      ),
                    ],
                  ),
                  if (_message != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _message!,
                      style: const TextStyle(
                        color: Color(0xFF8A5A00),
                        fontWeight: FontWeight.w800,
                        height: 1.6,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'قواعد الإشراف وتوثيق الخبير',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900),
                  ),
                  SizedBox(height: 8),
                  Text(
                    'المهندس لا يحصل على شارة موثّق إلا بعد مراجعة هويته وشهادته أو جهة عمله من المشرف. الأسئلة والصور تمر بمراجعة قبل النشر، وتُحذف أرقام الهواتف والعناوين التفصيلية وجرعات المبيدات غير الموثقة. يمكن الإبلاغ عن أي محتوى وإخفاؤه حتى يراجعه المشرف.',
                    style: TextStyle(height: 1.65),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _search,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              hintText: 'ابحث في أسئلتك المحفوظة',
              prefixIcon: Icon(Icons.search, color: _green),
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            'أسئلتي المحفوظة',
            style: TextStyle(fontSize: 19, fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 10),
          if (visible.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text('لا توجد أسئلة محفوظة بعد.'),
              ),
            )
          else
            for (final question in visible) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        question.title,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '${question.category}${question.crop.isEmpty ? '' : ' • ${question.crop}'}${question.center.isEmpty ? '' : ' • ${question.center}'}',
                        style: const TextStyle(color: _muted),
                      ),
                      const SizedBox(height: 8),
                      Text(question.body, style: const TextStyle(height: 1.6)),
                      if (question.imagePath.isNotEmpty &&
                          File(question.imagePath).existsSync()) ...[
                        const SizedBox(height: 10),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image.file(
                            File(question.imagePath),
                            height: 180,
                            width: double.infinity,
                            fit: BoxFit.cover,
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      Chip(
                        label: Text(
                          question.resolved
                              ? 'تم الحل محليًا'
                              : question.status == 'needs_edit'
                                  ? 'يحتاج تعديلًا قبل النشر'
                                  : 'بانتظار مراجعة المشرف',
                        ),
                      ),
                      for (final answer in question.localAnswers) ...[
                        const SizedBox(height: 8),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFFEAF5EA),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            'ملاحظة محلية غير منشورة: $answer',
                            style: const TextStyle(height: 1.6),
                          ),
                        ),
                      ],
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () => _addLocalAnswer(question),
                            icon: const Icon(Icons.note_add_outlined),
                            label: const Text('إضافة ملاحظة'),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _updateQuestion(
                              question.copyWith(
                                resolved: !question.resolved,
                              ),
                            ),
                            icon: Icon(
                              question.resolved
                                  ? Icons.restart_alt
                                  : Icons.check_circle_outline,
                            ),
                            label: Text(
                              question.resolved ? 'إعادة فتح' : 'تم الحل',
                            ),
                          ),
                          OutlinedButton.icon(
                            onPressed: () => _updateQuestion(
                              question.copyWith(reported: true),
                            ),
                            icon: const Icon(Icons.flag_outlined),
                            label: Text(
                              question.reported ? 'تم الإبلاغ' : 'إبلاغ',
                            ),
                          ),
                          IconButton(
                            tooltip: 'حذف السؤال',
                            onPressed: () async {
                              final updated = _questions
                                  .where((item) => item.id != question.id)
                                  .toList();
                              if (question.imagePath.isNotEmpty) {
                                final file = File(question.imagePath);
                                if (await file.exists()) await file.delete();
                              }
                              await _store.save(updated);
                              if (mounted) {
                                setState(() => _questions = updated);
                              }
                            },
                            icon: const Icon(Icons.delete_outline),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
            ],
        ],
      ),
    );
  }
}

class LocalPriceReport {
  const LocalPriceReport({
    required this.id,
    required this.product,
    required this.priceMin,
    required this.priceMax,
    required this.unit,
    required this.market,
    required this.governorate,
    required this.source,
    required this.observedAt,
    this.notes = '',
  });

  final String id;
  final String product;
  final double priceMin;
  final double priceMax;
  final String unit;
  final String market;
  final String governorate;
  final String source;
  final DateTime observedAt;
  final String notes;

  Map<String, dynamic> toJson() => {
        'id': id,
        'product': product,
        'price_min': priceMin,
        'price_max': priceMax,
        'unit': unit,
        'market': market,
        'governorate': governorate,
        'source': source,
        'observed_at': observedAt.toIso8601String(),
        'notes': notes,
        'verification_status': 'pending',
      };

  factory LocalPriceReport.fromJson(Map<String, dynamic> json) {
    return LocalPriceReport(
      id: _cleanText(json['id'], maxLength: 128),
      product: _cleanText(json['product'], maxLength: 160),
      priceMin: (json['price_min'] as num?)?.toDouble() ?? 0,
      priceMax: (json['price_max'] as num?)?.toDouble() ?? 0,
      unit: _cleanText(json['unit'], maxLength: 80),
      market: _cleanText(json['market'], maxLength: 160),
      governorate: _cleanText(json['governorate'], maxLength: 120),
      source: _cleanText(json['source'], maxLength: 200),
      observedAt: DateTime.tryParse(json['observed_at']?.toString() ?? '') ??
          DateTime.now(),
      notes: _cleanText(json['notes'], maxLength: 1000),
    );
  }
}

List<String> validateLocalPriceReport(LocalPriceReport report) {
  final errors = <String>[];
  if (report.product.trim().length < 2) errors.add('اكتب اسم المنتج.');
  if (report.priceMin <= 0 || report.priceMax <= 0) {
    errors.add('اكتب سعرًا أكبر من صفر.');
  }
  if (report.priceMin > report.priceMax) {
    errors.add('الحد الأدنى لا يمكن أن يكون أكبر من الحد الأعلى.');
  }
  if (report.unit.trim().isEmpty) errors.add('اكتب وحدة السعر.');
  if (report.market.trim().length < 2) errors.add('اكتب السوق أو مكان الرصد.');
  if (report.governorate.trim().length < 2) errors.add('اكتب المحافظة.');
  if (report.source.trim().length < 2) {
    errors.add('اكتب مصدر السعر؛ لا يُقبل سعر بلا مصدر.');
  }
  if (report.observedAt.isAfter(DateTime.now().add(const Duration(days: 1)))) {
    errors.add('تاريخ الرصد لا يمكن أن يكون في المستقبل.');
  }
  return errors;
}

String priceFreshnessLabel(DateTime observedAt, {DateTime? now}) {
  final days = (now ?? DateTime.now()).difference(observedAt).inDays;
  if (days <= 0) return 'رصد اليوم';
  if (days == 1) return 'رصد أمس';
  if (days <= 7) return 'عمر الرصد $days أيام';
  return 'رصد قديم منذ $days يومًا؛ تأكد من سعر اليوم';
}

class LocalPriceReportStore {
  static const _key = 'local_price_reports_pending_v1';

  Future<List<LocalPriceReport>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final result = <LocalPriceReport>[];
    for (final raw in prefs.getStringList(_key) ?? const []) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final report = LocalPriceReport.fromJson(decoded);
          if (report.id.isNotEmpty) result.add(report);
        }
      } catch (_) {}
    }
    return result;
  }

  Future<void> save(List<LocalPriceReport> reports) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(
      _key,
      reports.take(100).map((item) => jsonEncode(item.toJson())).toList(),
    );
  }
}

class LocalPriceReportsSection extends StatefulWidget {
  const LocalPriceReportsSection({super.key, this.onQueueSync});

  final QueueSyncCallback? onQueueSync;

  @override
  State<LocalPriceReportsSection> createState() =>
      _LocalPriceReportsSectionState();
}

class _LocalPriceReportsSectionState extends State<LocalPriceReportsSection> {
  final _store = LocalPriceReportStore();
  final _product = TextEditingController();
  final _min = TextEditingController();
  final _max = TextEditingController();
  final _unit = TextEditingController(text: 'كيلو');
  final _market = TextEditingController();
  final _governorate = TextEditingController(text: 'المنيا');
  final _source = TextEditingController();
  final _date = TextEditingController(
    text: DateTime.now().toIso8601String().substring(0, 10),
  );
  List<LocalPriceReport> _reports = [];
  String? _message;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _product.dispose();
    _min.dispose();
    _max.dispose();
    _unit.dispose();
    _market.dispose();
    _governorate.dispose();
    _source.dispose();
    _date.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final reports = await _store.load();
    if (mounted) setState(() => _reports = reports);
  }

  double? _parseNumber(String value) {
    return double.tryParse(
      value
          .replaceAll('٫', '.')
          .replaceAll(',', '.')
          .replaceAll(RegExp(r'[^0-9.]'), ''),
    );
  }

  Future<void> _save() async {
    final report = LocalPriceReport(
      id: '${DateTime.now().microsecondsSinceEpoch}-price',
      product: _product.text.trim(),
      priceMin: _parseNumber(_min.text) ?? 0,
      priceMax: _parseNumber(_max.text) ?? _parseNumber(_min.text) ?? 0,
      unit: _unit.text.trim(),
      market: _market.text.trim(),
      governorate: _governorate.text.trim(),
      source: _source.text.trim(),
      observedAt: DateTime.tryParse(_date.text.trim()) ?? DateTime.now(),
    );
    final errors = validateLocalPriceReport(report);
    if (errors.isNotEmpty) {
      setState(() => _message = errors.join('\n'));
      return;
    }
    final updated = [report, ..._reports];
    await _store.save(updated);
    if (widget.onQueueSync != null) {
      await widget.onQueueSync!('price_observation', report.toJson());
    }
    if (!mounted) return;
    setState(() {
      _reports = updated;
      _message =
          'اتحفظ الرصد بانتظار الاعتماد. لن يظهر كسعر موثّق قبل مراجعة المصدر والتاريخ والوحدة والسوق.';
      _product.clear();
      _min.clear();
      _max.clear();
      _market.clear();
      _source.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'أضف رصد سعر من السوق',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 6),
            const Text(
              'الرصد المحلي يبقى بانتظار الاعتماد، ولا يتحول إلى سعر موثّق بمجرد إدخاله.',
              style: TextStyle(color: _muted, height: 1.55),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('price_product'),
              controller: _product,
              decoration: const InputDecoration(labelText: 'المنتج'),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('price_min'),
                    controller: _min,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'أقل سعر'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _max,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'أعلى سعر'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _unit,
                    decoration: const InputDecoration(labelText: 'الوحدة'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const Key('price_market'),
                    controller: _market,
                    decoration: const InputDecoration(labelText: 'السوق'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _governorate,
                    decoration: const InputDecoration(labelText: 'المحافظة'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('price_source'),
              controller: _source,
              decoration: const InputDecoration(
                labelText: 'مصدر السعر',
                hintText: 'مثال: لوحة أسعار السوق أو تاجر بالاسم',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _date,
              decoration: const InputDecoration(
                labelText: 'تاريخ الرصد',
                hintText: '2026-12-26',
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const Key('price_save'),
              onPressed: _save,
              icon: const Icon(Icons.save_outlined),
              label: const Text('حفظ الرصد للاعتماد'),
            ),
            if (_message != null) ...[
              const SizedBox(height: 10),
              Text(
                _message!,
                style: const TextStyle(
                  color: Color(0xFF8A5A00),
                  fontWeight: FontWeight.w800,
                  height: 1.55,
                ),
              ),
            ],
            if (_reports.isNotEmpty) ...[
              const Divider(height: 28),
              const Text(
                'أرصاد بانتظار الاعتماد',
                style: TextStyle(fontWeight: FontWeight.w900),
              ),
              const SizedBox(height: 8),
              for (final report in _reports)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.pending_actions, color: _green),
                  title: Text(
                    '${report.product}: ${report.priceMin} - ${report.priceMax} جنيه/${report.unit}',
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  subtitle: Text(
                    '${report.market} • ${report.governorate} • المصدر: ${report.source}\n${priceFreshnessLabel(report.observedAt)}',
                  ),
                  isThreeLine: true,
                  trailing: IconButton(
                    tooltip: 'حذف الرصد',
                    onPressed: () async {
                      final updated = _reports
                          .where((item) => item.id != report.id)
                          .toList();
                      await _store.save(updated);
                      if (mounted) setState(() => _reports = updated);
                    },
                    icon: const Icon(Icons.delete_outline),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class IrrigationEstimate {
  const IrrigationEstimate({
    required this.weeklyWaterM3,
    required this.nitrogenKgPerFeddanWeek,
    required this.phosphorusKgPerFeddanWeek,
    required this.potassiumKgPerFeddanWeek,
    required this.nitrogenKgTotalWeek,
    required this.phosphorusKgTotalWeek,
    required this.potassiumKgTotalWeek,
    required this.growthStage,
    required this.growthFactor,
    required this.soilWaterFactor,
    required this.soilFertilizerFactor,
    required this.irrigationFactor,
    required this.warnings,
  });

  final double weeklyWaterM3;
  final double nitrogenKgPerFeddanWeek;
  final double phosphorusKgPerFeddanWeek;
  final double potassiumKgPerFeddanWeek;
  final double nitrogenKgTotalWeek;
  final double phosphorusKgTotalWeek;
  final double potassiumKgTotalWeek;
  final String growthStage;
  final double growthFactor;
  final double soilWaterFactor;
  final double soilFertilizerFactor;
  final double irrigationFactor;
  final List<String> warnings;
}

/// حساب استرشادي شفاف: يعرض العوامل المستخدمة، ويخصم رصيد تحليل التربة
/// الذي يدخله المستخدم فقط. لا يدّعي معايرة محلية غير موجودة.
IrrigationEstimate calculateIrrigationEstimate({
  required double baseWeeklyWaterPerFeddan,
  required double nitrogenKgPerFeddanSeason,
  required double phosphorusKgPerFeddanSeason,
  required double potassiumKgPerFeddanSeason,
  required int cropDurationDays,
  required double areaFeddan,
  required int ageDays,
  required String soil,
  required String irrigation,
  double soilNitrogenCreditKgPerFeddan = 0,
  double soilPhosphorusCreditKgPerFeddan = 0,
  double soilPotassiumCreditKgPerFeddan = 0,
}) {
  if (areaFeddan <= 0 || cropDurationDays <= 0 || ageDays < 0) {
    throw ArgumentError('المساحة والمدة والعمر يجب أن تكون قيمًا صالحة.');
  }
  final ratio = ageDays / cropDurationDays;
  final growthFactor = ratio < .2
      ? .65
      : ratio < .7
          ? 1.0
          : ratio < .9
              ? .85
              : .55;
  final growthStage = ratio < .2
      ? 'تأسيس ونمو مبكر'
      : ratio < .7
          ? 'نمو نشط'
          : ratio < .9
              ? 'اقتراب النضج'
              : 'نضج أو نهاية الموسم';
  final soilWaterFactor = soil == 'رملية'
      ? 1.2
      : soil == 'طينية'
          ? .85
          : 1.0;
  final soilFertilizerFactor = soil == 'رملية'
      ? 1.15
      : soil == 'طينية'
          ? .95
          : 1.0;
  final irrigationFactor = irrigation == 'تنقيط'
      ? .7
      : irrigation == 'رش'
          ? .85
          : 1.15;
  final weeks = math.max(1, (cropDurationDays / 7).ceil());
  double weeklyNutrient(double seasonTotal, double credit) {
    final adjusted = math.max(0, seasonTotal * soilFertilizerFactor - credit);
    return adjusted / weeks;
  }

  final nitrogen = weeklyNutrient(
    nitrogenKgPerFeddanSeason,
    soilNitrogenCreditKgPerFeddan,
  );
  final phosphorus = weeklyNutrient(
    phosphorusKgPerFeddanSeason,
    soilPhosphorusCreditKgPerFeddan,
  );
  final potassium = weeklyNutrient(
    potassiumKgPerFeddanSeason,
    soilPotassiumCreditKgPerFeddan,
  );
  final warnings = <String>[
    'الأرقام استرشادية وتحتاج معايرة حسب المحافظة والصنف والطقس وتحليل التربة وطريقة الري.',
    if (ageDays > cropDurationDays)
      'عمر النبات أكبر من مدة المحصول المعتادة؛ راجع تاريخ الزراعة أو الصنف.',
    if (areaFeddan > 1000)
      'المساحة كبيرة جدًا؛ تأكد من الوحدة قبل اعتماد الكميات.',
    if (soilNitrogenCreditKgPerFeddan > 0 ||
        soilPhosphorusCreditKgPerFeddan > 0 ||
        soilPotassiumCreditKgPerFeddan > 0)
      'تم خصم رصيد تحليل التربة الذي أدخلته فقط، ولم يضف التطبيق قيمًا من عنده.',
  ];
  return IrrigationEstimate(
    weeklyWaterM3: baseWeeklyWaterPerFeddan *
        areaFeddan *
        soilWaterFactor *
        irrigationFactor *
        growthFactor,
    nitrogenKgPerFeddanWeek: nitrogen,
    phosphorusKgPerFeddanWeek: phosphorus,
    potassiumKgPerFeddanWeek: potassium,
    nitrogenKgTotalWeek: nitrogen * areaFeddan,
    phosphorusKgTotalWeek: phosphorus * areaFeddan,
    potassiumKgTotalWeek: potassium * areaFeddan,
    growthStage: growthStage,
    growthFactor: growthFactor,
    soilWaterFactor: soilWaterFactor,
    soilFertilizerFactor: soilFertilizerFactor,
    irrigationFactor: irrigationFactor,
    warnings: warnings,
  );
}

class LibraryQualityCard extends StatelessWidget {
  const LibraryQualityCard({
    super.key,
    required this.total,
    required this.withImage,
    required this.withDiseaseImage,
    required this.withPlantingGuide,
    required this.withWeedsGuide,
  });

  final int total;
  final int withImage;
  final int withDiseaseImage;
  final int withPlantingGuide;
  final int withWeedsGuide;

  @override
  Widget build(BuildContext context) {
    Widget row(String label, int value) {
      final percent = total == 0 ? 0 : (value * 100 / total).round();
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          children: [
            Expanded(child: Text(label)),
            Text(
              '$value من $total ($percent%)',
              style: const TextStyle(fontWeight: FontWeight.w900),
            ),
          ],
        ),
      );
    }

    return Card(
      color: const Color(0xFFFFF8E1),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'اكتمال بيانات المكتبة',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 6),
            const Text(
              'الأرقام التالية من محتوى التطبيق الحالي، وليست مراجعة زراعية نهائية. البطاقة الناقصة تظهر عند اختيار مرشح «بيانات ناقصة».',
              style: TextStyle(color: _muted, height: 1.55),
            ),
            const SizedBox(height: 12),
            row('بطاقات لها صورة', withImage),
            row('بطاقات لها صورة مرض أو آفة', withDiseaseImage),
            row('بطاقات لها مواعيد زراعة وحصاد', withPlantingGuide),
            row('بطاقات لها حشائش مصاحبة', withWeedsGuide),
          ],
        ),
      ),
    );
  }
}

class PlantFavoriteButton extends StatefulWidget {
  const PlantFavoriteButton({super.key, required this.plantName});

  final String plantName;

  static const keyName = 'library_favorite_plants_v1';

  @override
  State<PlantFavoriteButton> createState() => _PlantFavoriteButtonState();
}

class _PlantFavoriteButtonState extends State<PlantFavoriteButton> {
  bool _favorite = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final favorites =
        prefs.getStringList(PlantFavoriteButton.keyName) ?? const [];
    if (mounted) {
      setState(() => _favorite = favorites.contains(widget.plantName));
    }
  }

  Future<void> _toggle() async {
    final prefs = await SharedPreferences.getInstance();
    final favorites = <String>{
      ...(prefs.getStringList(PlantFavoriteButton.keyName) ?? const []),
    };
    if (_favorite) {
      favorites.remove(widget.plantName);
    } else {
      favorites.add(widget.plantName);
    }
    await prefs.setStringList(
      PlantFavoriteButton.keyName,
      favorites.toList()..sort(),
    );
    if (mounted) setState(() => _favorite = !_favorite);
  }

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: _favorite ? 'إزالة من المفضلة' : 'إضافة إلى المفضلة',
      onPressed: _toggle,
      icon: Icon(
        _favorite ? Icons.favorite : Icons.favorite_border,
        color: _favorite ? Colors.red : _green,
      ),
    );
  }
}

class LocalCompletionHomeChip extends StatelessWidget {
  const LocalCompletionHomeChip({super.key, this.onQueueSync});

  final QueueSyncCallback? onQueueSync;

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      avatar: const Icon(Icons.groups_outlined, color: _green, size: 17),
      label: const Text('مجتمع المزارعين والخبراء'),
      backgroundColor: const Color(0xFFEAF5EA),
      side: const BorderSide(color: Color(0xFFDCE7DA)),
      onPressed: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => CommunityPage(onQueueSync: onQueueSync),
        ),
      ),
    );
  }
}

const localCompletionGold = _gold;
const localCompletionDeepGreen = _deepGreen;
