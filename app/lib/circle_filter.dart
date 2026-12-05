import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'common.dart';
import 'session.dart';

/// Whether Aktuelles, Nachrichten and Einkaufen show all circles of the user, or only
/// the one in view. One choice for all three, kept on the device; see [setAllCircles].
final allCircles = ValueNotifier(true);

const _allCirclesKey = 'all_circles';

/// What each area kept on its own before they shared one choice.
const _formerKeys = ['activities_all_circles', 'messages_all_circles'];

bool _allCirclesRead = false;

/// Reads the choice from the device, once.
Future<void> readAllCircles() async {
  if (_allCirclesRead) return;
  _allCirclesRead = true;
  try {
    final prefs = await SharedPreferences.getInstance();
    final stored =
        prefs.getBool(_allCirclesKey) ?? [for (final key in _formerKeys) prefs.getBool(key)].nonNulls.firstOrNull;
    if (stored != null) allCircles.value = stored;
  } catch (_) {
    // Without storage, as in tests, it stays as it is.
  }
}

Future<void> setAllCircles(bool all) async {
  _allCirclesRead = true;
  allCircles.value = all;
  try {
    await (await SharedPreferences.getInstance()).setBool(_allCirclesKey, all);
  } catch (_) {
    // Holds for now.
  }
}

/// All circles or only the one in view, top right in Aktuelles, Nachrichten and
/// Einkaufen. Only there when the user is in more than one circle.
class CircleFilter extends StatelessWidget {
  const CircleFilter({super.key, this.buttonKey});

  /// The key of the button itself, which is not there with only one circle.
  final Key? buttonKey;

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    if (session.families.length < 2) return const SizedBox.shrink();
    return ValueListenableBuilder(
      valueListenable: allCircles,
      builder: (context, all, _) => PopupMenuButton<bool>(
        key: buttonKey,
        tooltip: 'Kreise filtern',
        icon: Icon(all ? Icons.filter_list : Icons.filter_alt),
        position: PopupMenuPosition.under,
        onSelected: setAllCircles,
        itemBuilder: (context) => [
          CheckedPopupMenuItem(value: true, checked: all, child: const Text('Alle Kreise')),
          CheckedPopupMenuItem(
            value: false,
            checked: !all,
            child: Text('Nur ${session.current?.name ?? 'aktueller Kreis'}'),
          ),
        ],
      ),
    );
  }
}

/// Puts [familyId] in view, for what opens from a list of all circles to work in its
/// circle. False if that circle is gone or could not be selected.
Future<bool> selectCircle(BuildContext context, String? familyId) async {
  final session = SessionScope.of(context);
  if (familyId == null || familyId == session.current?.id) return true;
  final family = session.families.where((f) => f.id == familyId).firstOrNull;
  final messenger = ScaffoldMessenger.of(context);
  if (family == null) {
    messenger.showSnackBar(const SnackBar(content: Text('Diesen Kreis gibt es für dich nicht mehr.')));
    return false;
  }
  final ok = await guarded(context, () => session.select(family));
  if (ok) messenger.showSnackBar(SnackBar(content: Text('Gewechselt zu ${family.name}')));
  return ok;
}

/// The circle an entry belongs to, in its color.
class CircleLabel extends StatelessWidget {
  const CircleLabel(this.familyId, {super.key});

  final String familyId;

  @override
  Widget build(BuildContext context) {
    final family = SessionScope.of(context).families.where((f) => f.id == familyId).firstOrNull;
    if (family == null) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final header = familyHeaderColors(family);
    final background = header.background ?? scheme.secondaryContainer;
    final foreground = header.foreground ?? scheme.onSecondaryContainer;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 96),
      child: Container(
        key: ValueKey('circle-$familyId'),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(10)),
        child: Text(
          family.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall?.copyWith(color: foreground),
        ),
      ),
    );
  }
}
