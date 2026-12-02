import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../common.dart';
import '../session.dart';
import 'event_edit_screen.dart' show PlaceMap;

final _decimal = NumberFormat('0.#', 'de');
final _coordinate = NumberFormat('0.00000', 'de');
final _megapixels = NumberFormat('0.0', 'de');
final _takenKey = DateFormat('yyyy-MM-ddTHH:mm:ss');

/// When a photo was taken, as the camera's clock showed it; uploads without EXIF carry a
/// UTC time, which shows local.
DateTime? _parseTaken(String? value) {
  final taken = DateTime.tryParse(value ?? '');
  return taken != null && taken.isUtc ? taken.toLocal() : taken;
}

/// What is known about a photo: the description and when it was taken, which its owner
/// may change, then the camera, the exposure, the file and where it was taken, with a
/// piece of the map. Pops with the new description and taken_at once saved.
class PhotoInfoScreen extends StatefulWidget {
  const PhotoInfoScreen({super.key, required this.familyId, required this.photoId});

  final String familyId;
  final String photoId;

  @override
  State<PhotoInfoScreen> createState() => _PhotoInfoScreenState();
}

class _PhotoInfoScreenState extends State<PhotoInfoScreen> {
  final _description = TextEditingController();
  DateTime? _taken;
  String _savedDescription = '';
  DateTime? _savedTaken;
  bool _saving = false;

  String get _path => '/api/families/${widget.familyId}/photos/images/${widget.photoId}';

  bool get _dirty => _description.text.trim() != _savedDescription || _taken != _savedTaken;

  @override
  void initState() {
    super.initState();
    _description.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _description.dispose();
    super.dispose();
  }

  Future<Map<String, dynamic>> _load() async {
    final info = (await SessionScope.of(context).api.get('$_path/info')) as Map<String, dynamic>;
    _savedDescription = info['description'] as String? ?? '';
    _description.text = _savedDescription;
    _savedTaken = _taken = _parseTaken(info['taken_at'] as String?);
    return info;
  }

  Future<void> _pickTaken() async {
    final current = _taken ?? DateTime.now();
    final day = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(1800),
      lastDate: DateTime(2200),
      helpText: 'Aufgenommen am',
    );
    if (day == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(current),
      helpText: 'Aufgenommen um',
    );
    if (!mounted) return;
    final at = time ?? TimeOfDay.fromDateTime(current);
    setState(() => _taken = DateTime(day.year, day.month, day.day, at.hour, at.minute, current.second));
  }

  Future<void> _save() async {
    final api = SessionScope.of(context).api;
    final navigator = Navigator.of(context);
    final taken = _takenKey.format(_taken!);
    final description = _description.text.trim();
    setState(() => _saving = true);
    final ok = await guarded(context, () => api.put(_path, {'description': description, 'taken_at': taken}));
    if (mounted) setState(() => _saving = false);
    if (ok) navigator.pop({'description': description, 'taken_at': taken});
  }

  static String _exposure(num seconds) =>
      seconds >= 1 ? '${_decimal.format(seconds)} s' : '1/${(1 / seconds).round()} s';

  /// The focal length, and as on 35 mm film where that differs, as phones have it.
  static String _focal(num mm, num? kb) => kb == null || kb.round() == mm.round()
      ? '${_decimal.format(mm)} mm'
      : '${_decimal.format(mm)} mm (KB ${kb.round()} mm)';

  static String _openStreetMap(num lat, num lon) =>
      'https://www.openstreetmap.org/?mlat=$lat&mlon=$lon#map=16/$lat/$lon';

  Widget _row(IconData icon, String title, String? subtitle, {Key? key, VoidCallback? onTap, Widget? trailing}) =>
      ListTile(
        key: key,
        contentPadding: EdgeInsets.zero,
        leading: Icon(icon),
        title: Text(title),
        subtitle: subtitle == null || subtitle.isEmpty ? null : Text(subtitle),
        trailing: trailing,
        onTap: onTap,
      );

  @override
  Widget build(BuildContext context) {
    return AsyncView<Map<String, dynamic>>(
      load: _load,
      builder: (context, info) {
        final canEdit = info['can_edit'] == true;
        final taken = _taken;
        final exposure = [
          if (info['f_number'] case final num f) 'f/${_decimal.format(f)}',
          if (info['exposure'] case final num t) _exposure(t),
          if (info['iso'] case final num iso) 'ISO $iso',
          if (info['focal_length'] case final num mm) _focal(mm, info['focal_35mm'] as num?),
        ];
        final width = (info['width'] as num?)?.toInt() ?? 0;
        final height = (info['height'] as num?)?.toInt() ?? 0;
        final format = (info['mime'] as String? ?? '').replaceFirst('image/', '').toUpperCase();
        final created = _parseTaken(info['created_at'] as String?);
        final owner = info['owner_name'] as String? ?? '';
        final lat = info['latitude'] as num?;
        final lon = info['longitude'] as num?;
        final altitude = info['altitude'] as num?;
        final description = _description.text.trim();
        return Scaffold(
          appBar: AppBar(
            title: const Text('Infos'),
            actions: [
              if (canEdit)
                TextButton(
                  key: const Key('photo-info-save'),
                  onPressed: _saving || !_dirty || taken == null ? null : _save,
                  child: const Text('Speichern'),
                ),
              const SizedBox(width: 8),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 680),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (canEdit)
                        TextField(
                          key: const Key('photo-info-description'),
                          controller: _description,
                          minLines: 2,
                          maxLines: 6,
                          maxLength: 2000,
                          textCapitalization: TextCapitalization.sentences,
                          decoration: const InputDecoration(
                            labelText: 'Beschreibung',
                            hintText: 'Was ist auf dem Foto?',
                            border: OutlineInputBorder(),
                          ),
                        )
                      else if (description.isNotEmpty)
                        _row(Icons.notes, description, 'Beschreibung'),
                      _row(
                        Icons.event,
                        taken == null ? 'Unbekannt' : '${dateFormat.format(taken)}, ${timeFormat.format(taken)}',
                        'Aufgenommen',
                        key: const Key('photo-info-taken'),
                        onTap: canEdit ? _pickTaken : null,
                        trailing: canEdit ? const Icon(Icons.edit_outlined) : null,
                      ),
                      if (info['camera'] case final String camera) _row(Icons.photo_camera_outlined, camera, 'Gerät'),
                      if (info['lens'] case final String lens) _row(Icons.camera_outlined, lens, 'Objektiv'),
                      if (exposure.isNotEmpty) _row(Icons.tune, exposure.join(' · '), 'Aufnahme'),
                      _row(
                        Icons.insert_drive_file_outlined,
                        info['name'] as String? ?? '',
                        [
                          formatFileSize((info['size'] as num?) ?? 0).replaceAll('.', ','),
                          if (width > 0 && height > 0)
                            '$width × $height (${_megapixels.format(width * height / 1e6)} MP)',
                          if (format.isNotEmpty) format,
                        ].join(' · '),
                      ),
                      if (created != null)
                        _row(
                          Icons.cloud_upload_outlined,
                          '${dateFormat.format(created)}, ${timeFormat.format(created)}',
                          owner.isEmpty ? 'Hochgeladen' : 'Hochgeladen von $owner',
                        ),
                      if (lat != null && lon != null) ...[
                        _row(
                          Icons.place_outlined,
                          '${_coordinate.format(lat.abs())}° ${lat >= 0 ? 'N' : 'S'}, '
                          '${_coordinate.format(lon.abs())}° ${lon >= 0 ? 'O' : 'W'}',
                          altitude == null ? 'Ort' : 'Ort · ${altitude.round()} m über dem Meer',
                          key: const Key('photo-info-place'),
                          onTap: () =>
                              launchUrl(Uri.parse(_openStreetMap(lat, lon)), mode: LaunchMode.externalApplication),
                          trailing: const Icon(Icons.open_in_new),
                        ),
                        PlaceMap(
                          lat: lat.toDouble(),
                          lon: lon.toDouble(),
                          onTap: () =>
                              launchUrl(Uri.parse(_openStreetMap(lat, lon)), mode: LaunchMode.externalApplication),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
