import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _green = Color(0xFF1B5E20);
const _muted = Color(0xFF526158);

/// Local crop listing (seed of the agricultural exchange).
///
/// Listings are stored on the farmer's device only for now. The JSON shape
/// below is the one that will be sent to the shared server once accounts
/// and the backend are activated; nothing is uploaded yet and no buyer
/// sees these listings until then.
class CropListing {
  final String id;
  final String crop;
  final String quantity;
  final String unit;
  final String centre;
  final String expectedHarvest;
  final String askingPrice;
  final String notes;
  final bool sold;
  final String createdAt;

  const CropListing({
    required this.id,
    required this.crop,
    required this.quantity,
    required this.unit,
    required this.centre,
    required this.expectedHarvest,
    required this.askingPrice,
    required this.notes,
    required this.sold,
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'crop': crop,
        'quantity': quantity,
        'unit': unit,
        'centre': centre,
        'expected_harvest': expectedHarvest,
        'asking_price': askingPrice,
        'notes': notes,
        'sold': sold,
        'created_at': createdAt,
      };

  factory CropListing.fromJson(Map<String, dynamic> json) => CropListing(
        id: json['id']?.toString() ?? '',
        crop: json['crop']?.toString() ?? '',
        quantity: json['quantity']?.toString() ?? '',
        unit: json['unit']?.toString() ?? 'طن',
        centre: json['centre']?.toString() ?? '',
        expectedHarvest: json['expected_harvest']?.toString() ?? '',
        askingPrice: json['asking_price']?.toString() ?? '',
        notes: json['notes']?.toString() ?? '',
        sold: json['sold'] == true,
        createdAt: json['created_at']?.toString() ?? '',
      );

  CropListing copyWith({bool? sold}) => CropListing(
        id: id,
        crop: crop,
        quantity: quantity,
        unit: unit,
        centre: centre,
        expectedHarvest: expectedHarvest,
        askingPrice: askingPrice,
        notes: notes,
        sold: sold ?? this.sold,
        createdAt: createdAt,
      );
}

class CropListingPage extends StatefulWidget {
  const CropListingPage({super.key});

  @override
  State<CropListingPage> createState() => _CropListingPageState();
}

class _CropListingPageState extends State<CropListingPage> {
  static const _storageKey = 'crop_listings_v1';
  static const _centres = <String>[
    'ملوي',
    'دير مواس',
    'أبو قرقاص',
    'المنيا',
    'سمالوط',
    'مطاي',
    'بني مزار',
    'مغاغة',
    'العدوة',
    'أخرى',
  ];
  static const _units = <String>['طن', 'قنطار', 'أردب', 'كيلو', 'فدان قائم'];

  final _crop = TextEditingController();
  final _quantity = TextEditingController();
  final _harvest = TextEditingController();
  final _price = TextEditingController();
  final _notes = TextEditingController();
  String _unit = 'طن';
  String _centre = 'ملوي';
  List<CropListing> _listings = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _crop.dispose();
    _quantity.dispose();
    _harvest.dispose();
    _price.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    var listings = <CropListing>[];
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          listings = decoded
              .whereType<Map<String, dynamic>>()
              .map(CropListing.fromJson)
              .toList();
        }
      } catch (_) {
        listings = [];
      }
    }
    if (!mounted) return;
    setState(() {
      _listings = listings;
      _loading = false;
    });
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _storageKey,
      jsonEncode(_listings.map((l) => l.toJson()).toList()),
    );
  }

  Future<void> _add() async {
    if (_crop.text.trim().isEmpty || _quantity.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('اكتب اسم المحصول والكمية على الأقل')),
      );
      return;
    }
    final listing = CropListing(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      crop: _crop.text.trim(),
      quantity: _quantity.text.trim(),
      unit: _unit,
      centre: _centre,
      expectedHarvest: _harvest.text.trim(),
      askingPrice: _price.text.trim(),
      notes: _notes.text.trim(),
      sold: false,
      createdAt: DateTime.now().toIso8601String(),
    );
    setState(() => _listings = [listing, ..._listings]);
    await _save();
    _crop.clear();
    _quantity.clear();
    _harvest.clear();
    _price.clear();
    _notes.clear();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('اتحفظ العرض على جهازك')),
    );
  }

  Future<void> _toggleSold(CropListing listing) async {
    setState(() {
      _listings = _listings
          .map((l) => l.id == listing.id ? l.copyWith(sold: !l.sold) : l)
          .toList();
    });
    await _save();
  }

  Future<void> _delete(CropListing listing) async {
    setState(
        () => _listings = _listings.where((l) => l.id != listing.id).toList());
    await _save();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('اعرض محصولك للبيع')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              children: [
                const Card(
                  color: Color(0xFFFFF8E1),
                  child: Padding(
                    padding: EdgeInsets.all(16),
                    child: Text(
                      'دي بذرة البورصة الزراعية: عرضك بيتحفظ على جهازك دلوقتي، ولما تتفعل الحسابات والخادم المشترك هيظهر للمشترين والمصانع وشركات التصدير. لحد وقتها محدش بيشوفه غيرك.',
                      style:
                          TextStyle(height: 1.65, fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _crop,
                  decoration: const InputDecoration(
                    labelText: 'المحصول',
                    hintText: 'مثال: بطاطس، قمح، طماطم',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _quantity,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'الكمية',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: _unit,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'الوحدة',
                          border: OutlineInputBorder(),
                        ),
                        items: _units
                            .map((u) =>
                                DropdownMenuItem(value: u, child: Text(u)))
                            .toList(),
                        onChanged: (v) => setState(() => _unit = v ?? _unit),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: _centre,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'المركز',
                    border: OutlineInputBorder(),
                  ),
                  items: _centres
                      .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                      .toList(),
                  onChanged: (v) => setState(() => _centre = v ?? _centre),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _harvest,
                  decoration: const InputDecoration(
                    labelText: 'موعد الحصاد المتوقع',
                    hintText: 'مثال: بعد شهر، أو جاهز دلوقتي',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _price,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'السعر المطلوب للوحدة (اختياري)',
                    hintText: 'بالجنيه',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _notes,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'ملحوظات: الصنف والجودة والتعبئة',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _add,
                    icon: const Icon(Icons.storefront_outlined),
                    label: const Text('احفظ العرض'),
                  ),
                ),
                const SizedBox(height: 20),
                const Text(
                  'عروضي',
                  style: TextStyle(
                      fontSize: 19, fontWeight: FontWeight.w900, color: _green),
                ),
                const SizedBox(height: 8),
                if (_listings.isEmpty)
                  const Text(
                    'لسه ما عرضتش محصول. املأ الخانات اللي فوق واحفظ أول عرض.',
                    style: TextStyle(color: _muted, height: 1.6),
                  ),
                for (final listing in _listings) ...[
                  Card(
                    child: ListTile(
                      leading: CircleAvatar(
                        backgroundColor: const Color(0xFFEAF5EA),
                        child: Icon(
                          listing.sold
                              ? Icons.check_circle_outline
                              : Icons.agriculture_outlined,
                          color: _green,
                        ),
                      ),
                      title: Text(
                        '${listing.crop} — ${listing.quantity} ${listing.unit}',
                        style: const TextStyle(fontWeight: FontWeight.w900),
                      ),
                      subtitle: Text(
                        [
                          listing.centre,
                          if (listing.expectedHarvest.isNotEmpty)
                            'الحصاد: ${listing.expectedHarvest}',
                          if (listing.askingPrice.isNotEmpty)
                            'المطلوب: ${listing.askingPrice} جنيه/${listing.unit}',
                          if (listing.notes.isNotEmpty) listing.notes,
                          if (listing.sold) 'اتباع',
                        ].join(' • '),
                        style: const TextStyle(height: 1.5),
                      ),
                      isThreeLine: true,
                      trailing: PopupMenuButton<String>(
                        onSelected: (value) {
                          if (value == 'sold') _toggleSold(listing);
                          if (value == 'delete') _delete(listing);
                        },
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 'sold',
                            child: Text(
                                listing.sold ? 'رجّعه معروض' : 'علّم كمباع'),
                          ),
                          const PopupMenuItem(
                            value: 'delete',
                            child: Text('احذف العرض'),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
              ],
            ),
    );
  }
}
