import 'package:flutter/material.dart';
import 'api_service.dart';

/// QR / konum ile açılan "kimi arayacaksınız" penceresi.
/// Liste (daire sırasına göre, aramalı) + Numaratör (harfli daireler dahil: A-1, ZH-1, 5 ...).
Future<void> showResidentPicker(
  BuildContext context, {
  required List<dynamic> residents,
  required String buildingName,
  required void Function(Map<String, dynamic> r) onCall,
  void Function(Map<String, dynamic> r)? onRing,
}) {
  return showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => ResidentPickerSheet(
      residents: residents,
      buildingName: buildingName,
      onCall: (r) {
        Navigator.pop(ctx);
        onCall(r);
      },
      onRing: onRing,
    ),
  );
}

/// "A-1", "a1", "A 1" -> "A1"
String daireNorm(String s) =>
    s.toUpperCase().replaceAll(RegExp(r'[\s\-_/.]'), '').replaceAll('İ', 'I');

/// Daire sıralaması: önce harf öneki (A, B, ..., ZH), sonra sayılar sayısal olarak.
int daireKarsilastir(String a, String b) {
  final re = RegExp(r'(\d+)|(\D+)');
  final pa = re.allMatches(a.toUpperCase()).map((m) => m.group(0)!).toList();
  final pb = re.allMatches(b.toUpperCase()).map((m) => m.group(0)!).toList();
  for (var i = 0; i < pa.length && i < pb.length; i++) {
    final x = pa[i], y = pb[i];
    final nx = int.tryParse(x), ny = int.tryParse(y);
    int c;
    if (nx != null && ny != null) {
      c = nx.compareTo(ny);
    } else if (nx != null) {
      c = -1; // sayı harften önce
    } else if (ny != null) {
      c = 1;
    } else {
      c = x.replaceAll('-', '').compareTo(y.replaceAll('-', ''));
    }
    if (c != 0) return c;
  }
  return pa.length.compareTo(pb.length);
}

class ResidentPickerSheet extends StatefulWidget {
  final List<dynamic> residents;
  final String buildingName;
  final void Function(Map<String, dynamic> r) onCall;
  final void Function(Map<String, dynamic> r)? onRing;
  const ResidentPickerSheet({
    super.key,
    required this.residents,
    required this.buildingName,
    required this.onCall,
    this.onRing,
  });

  @override
  State<ResidentPickerSheet> createState() => _ResidentPickerSheetState();
}

class _ResidentPickerSheetState extends State<ResidentPickerSheet> {
  static const _red = Color(0xFFE63946);
  static const _navy = Color(0xFF14213D);

  late final List<Map<String, dynamic>> _sirali;
  late final List<String> _harfler;
  bool _numarator = false;
  String _query = '';
  String? _daireFiltre; // numaratörden birden çok kişi çıkınca
  String _pad = '';
  String? _padHata;
  final _aramaCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _sirali = widget.residents.map((e) => Map<String, dynamic>.from(e as Map)).toList()
      ..sort((a, b) {
        final c = daireKarsilastir((a['flatNo'] ?? '').toString(), (b['flatNo'] ?? '').toString());
        if (c != 0) return c;
        return (a['name'] ?? '').toString().compareTo((b['name'] ?? '').toString());
      });
    final hs = <String>{};
    for (final r in _sirali) {
      final m = RegExp(r'^([^\d\s\-]+)').firstMatch((r['flatNo'] ?? '').toString().trim());
      if (m != null) hs.add(m.group(1)!.toUpperCase());
    }
    _harfler = hs.toList()..sort((a, b) => daireKarsilastir(a, b));
  }

  @override
  void dispose() {
    _aramaCtrl.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> get _liste {
    if (_daireFiltre != null) {
      return _sirali.where((r) => daireNorm((r['flatNo'] ?? '').toString()) == _daireFiltre).toList();
    }
    if (_query.isEmpty) return _sirali;
    final qn = daireNorm(_query);
    return _sirali.where((r) {
      final name = (r['name'] ?? '').toString().toLowerCase();
      final flat = (r['flatNo'] ?? '').toString();
      return name.contains(_query.toLowerCase()) || (qn.isNotEmpty && daireNorm(flat).startsWith(qn));
    }).toList();
  }

  // ---------- Numaratör ----------
  void _tus(String t) {
    setState(() {
      _padHata = null;
      if (_harfler.contains(t)) {
        _pad = '$t-';
      } else if (_pad.length < 8) {
        _pad += t;
      }
    });
  }

  void _sil() {
    setState(() {
      _padHata = null;
      if (_pad.isEmpty) return;
      _pad = _pad.substring(0, _pad.length - 1);
      if (_pad.endsWith('-')) _pad = _pad.substring(0, _pad.length - 1);
    });
  }

  void _padAra() {
    final n = daireNorm(_pad);
    if (n.isEmpty) return;
    final bulunan = _sirali.where((r) => daireNorm((r['flatNo'] ?? '').toString()) == n).toList();
    if (bulunan.isEmpty) {
      setState(() => _padHata = '$_pad diye bir daire yok');
      return;
    }
    if (bulunan.length == 1) {
      widget.onCall(bulunan.first);
      return;
    }
    // Dairede birden fazla kişi: listede seçtir
    setState(() {
      _daireFiltre = n;
      _numarator = false;
    });
  }

  Widget _tusWidget(String label, {VoidCallback? onTap, Color? bg, Color? fg, IconData? icon}) {
    return Padding(
      padding: const EdgeInsets.all(5),
      child: Material(
        color: bg ?? const Color(0xFFF2F4F8),
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap ?? () => _tus(label),
          child: SizedBox(
            height: 58,
            child: Center(
              child: icon != null
                  ? Icon(icon, color: fg ?? _navy)
                  : Text(label,
                      style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: fg ?? _navy)),
            ),
          ),
        ),
      ),
    );
  }

  Widget _numaratorGorunum(ScrollController controller) {
    final ornek = _sirali.isNotEmpty ? (_sirali.first['flatNo'] ?? '').toString() : '';
    final rakamlar = [
      ['1', '2', '3'],
      ['4', '5', '6'],
      ['7', '8', '9'],
    ];
    return ListView(
      controller: controller,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      children: [
        Container(
          height: 64,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _padHata != null ? _red : const Color(0xFFE3E6EE), width: 1.5),
          ),
          child: Text(
            _pad.isEmpty ? (ornek.isNotEmpty ? 'Daire seçin (örn. $ornek)' : 'Daire numarası') : _pad,
            style: TextStyle(
              fontSize: _pad.isEmpty ? 16 : 30,
              fontWeight: _pad.isEmpty ? FontWeight.w500 : FontWeight.w800,
              color: _pad.isEmpty ? Colors.grey : _navy,
              letterSpacing: _pad.isEmpty ? 0 : 2,
            ),
          ),
        ),
        SizedBox(
          height: 26,
          child: Center(
            child: Text(_padHata ?? '',
                style: const TextStyle(color: _red, fontWeight: FontWeight.w600)),
          ),
        ),
        if (_harfler.isNotEmpty) ...[
          GridView.count(
            crossAxisCount: 5,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            childAspectRatio: 1.25,
            children: [
              for (final h in _harfler)
                _tusWidget(h, bg: const Color(0xFFFFF1F2), fg: _red),
            ],
          ),
          const Divider(height: 14),
        ],
        for (final satir in rakamlar)
          Row(children: [for (final d in satir) Expanded(child: _tusWidget(d))]),
        Row(children: [
          Expanded(child: _tusWidget('', icon: Icons.backspace_outlined, onTap: _sil)),
          Expanded(child: _tusWidget('0')),
          Expanded(
            child: _tusWidget('', icon: Icons.call, bg: _red, fg: Colors.white, onTap: _padAra),
          ),
        ]),
      ],
    );
  }

  // ---------- Liste ----------
  Widget _listeGorunum(ScrollController controller) {
    final liste = _liste;
    return Column(
      children: [
        if (_daireFiltre == null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _aramaCtrl,
              decoration: InputDecoration(
                hintText: 'Daire no veya isim ara...',
                prefixIcon: const Icon(Icons.search, size: 20),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => setState(() {
                          _aramaCtrl.clear();
                          _query = '';
                        }),
                      ),
                filled: true,
                fillColor: const Color(0xFFF2F4F8),
                contentPadding: const EdgeInsets.symmetric(vertical: 0),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
              onChanged: (v) => setState(() => _query = v.trim()),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: Text('Daire ${liste.isNotEmpty ? liste.first['flatNo'] : ''} — kimi arıyorsunuz?',
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
                TextButton(
                  onPressed: () => setState(() => _daireFiltre = null),
                  child: const Text('Tümü'),
                ),
              ],
            ),
          ),
        const SizedBox(height: 6),
        if (liste.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Text('Sonuç bulunamadı', style: TextStyle(color: Colors.grey)),
          ),
        Expanded(
          child: ListView.builder(
            controller: controller,
            itemCount: liste.length,
            itemBuilder: (_, i) {
              final r = liste[i];
              final daire = (r['flatNo'] ?? '').toString();
              final onceki = i > 0 ? (liste[i - 1]['flatNo'] ?? '').toString() : null;
              final baslik = daire != onceki;
              final photo = (r['photoUrl'] ?? '').toString();
              final isOnline = r['isOnline'] == true;
              final hasPhoto = photo.isNotEmpty;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (baslik)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                      child: Text(daire.isEmpty ? 'Diğer' : 'Daire $daire',
                          style: const TextStyle(
                              fontSize: 12.5, fontWeight: FontWeight.w800, color: Colors.grey)),
                    ),
                  ListTile(
                    leading: CircleAvatar(
                      backgroundColor: isOnline ? Colors.green.shade50 : Colors.grey.shade100,
                      backgroundImage: hasPhoto ? NetworkImage(ApiService.fullPhotoUrl(photo)) : null,
                      onBackgroundImageError: hasPhoto ? (_, __) {} : null,
                      child: !hasPhoto
                          ? Icon(Icons.person, color: isOnline ? Colors.green : Colors.grey)
                          : null,
                    ),
                    title: Text((r['name'] ?? 'İsimsiz').toString()),
                    subtitle: Text('Daire ${daire.isEmpty ? '?' : daire}'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (widget.onRing != null)
                          IconButton(
                            onPressed: () => widget.onRing!(r),
                            icon: const Icon(Icons.notifications_active, color: Color(0xFFE8830C)),
                            tooltip: 'Zil Çal',
                          ),
                        FilledButton.tonalIcon(
                          onPressed: () => widget.onCall(r),
                          icon: const Icon(Icons.call, size: 18),
                          label: const Text('Ara'),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.75,
        minChildSize: 0.4,
        maxChildSize: 0.95,
        builder: (_, controller) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(widget.buildingName,
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, icon: Icon(Icons.list), label: Text('Liste')),
                  ButtonSegment(value: true, icon: Icon(Icons.dialpad), label: Text('Numaratör')),
                ],
                selected: {_numarator},
                onSelectionChanged: (s) => setState(() {
                  _numarator = s.first;
                  _padHata = null;
                  FocusScope.of(context).unfocus();
                }),
              ),
            ),
            Expanded(child: _numarator ? _numaratorGorunum(controller) : _listeGorunum(controller)),
          ],
        ),
      ),
    );
  }
}
