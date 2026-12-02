import 'package:flutter/material.dart';

import '../beta_notice.dart';
import '../common.dart';
import '../notifications/activity_notifier.dart';
import '../session.dart';
import 'activity_screen.dart';
import 'calendar_screen.dart';
import 'files_screens.dart';
import 'lists_screen.dart';
import 'meals_screen.dart';
import 'members_screen.dart';
import 'messages_screen.dart';
import 'photos_screen.dart';
import 'profile_screen.dart';
import 'settings_screen.dart';
import 'shopping_screen.dart';
import 'special_days_screen.dart';

class _Area {
  const _Area(
    this.title,
    this.subtitle,
    this.icon,
    this.color,
    this.page, {
    this.comingSoon = false,
    this.showsUnread = false,
    this.showsUnreadMessages = false,
  });

  final String title;
  final String subtitle;
  final IconData icon;
  final Color color;
  final Widget page;

  /// Not released yet: the tile shows that and cannot be opened. To release an area,
  /// remove the flag from it in [_areasFor].
  final bool comingSoon;

  /// Shows the number of unread entries of Aktuelles.
  final bool showsUnread;

  /// Shows the number of unread messages.
  final bool showsUnreadMessages;
}

/// The areas in their order. The administration is the admins' alone and comes last.
List<_Area> _areasFor(FamilyType type, {required bool isAdmin}) => [
  const _Area(
    'Aktuelles',
    'Was steht an, was ist passiert',
    Icons.notifications_outlined,
    Color(0xFFB5452F),
    ActivityScreen(),
    showsUnread: true,
  ),
  _Area(
    'Nachrichten',
    type.chat,
    Icons.chat_bubble_outline,
    const Color(0xFF7B4FB0),
    const MessagesScreen(),
    showsUnreadMessages: true,
  ),
  const _Area('Kalender', 'Termine', Icons.calendar_month, Color(0xFF3567B5), CalendarScreen()),
  const _Area('Einkaufen', 'Einkaufslisten', Icons.shopping_cart_outlined, Color(0xFF5E8C2B), ShoppingScreen()),
  const _Area('Fotos', 'Meine Fotos & Alben', Icons.photo_library_outlined, Color(0xFFB83E6F), PhotosScreen()),
  const _Area('Listen', 'Aufgaben', Icons.checklist, Color(0xFF2E7D5B), ListsScreen(), comingSoon: true),
  const _Area('Dokumente', 'Wichtige Unterlagen', Icons.folder_outlined, Color(0xFF8A6D1F), DocumentsScreen(), comingSoon: true),
  const _Area('Mahlzeiten', 'Essensplaner', Icons.restaurant_menu, Color(0xFFC2571A), MealsScreen(), comingSoon: true),
  const _Area('Besondere Tage', 'Festtage & Gedenktage', Icons.celebration_outlined, Color(0xFF1E8A99), SpecialDaysScreen(), comingSoon: true),
  // Named after the kind of family, for everyone in it.
  _Area(type.label, 'Mitglieder', Icons.groups_outlined, const Color(0xFF3F7D8C), const MembersScreen()),
  if (isAdmin) _Area('Verwaltung', 'Mitglieder & Einstellungen', Icons.settings_outlined, const Color(0xFF55636B), const SettingsScreen()),
];

class DashboardScreen extends StatelessWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    final family = session.current;
    if (family == null) return const _NoFamilyScreen();
    final areas = _areasFor(family.type, isAdmin: family.isAdmin);
    final header = familyHeaderColors(family);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: header.background,
        foregroundColor: header.foreground,
        // Keeps the color steady instead of tinting it once the page scrolls.
        scrolledUnderElevation: header.background == null ? null : 0,
        title: const _FamilySwitcher(),
        actions: [
          IconButton(
            tooltip: 'Profil',
            icon: UserAvatar(session.displayName, color: family.color, photo: family.avatar),
            onPressed: () => Navigator.of(
              context,
            ).push(MaterialPageRoute(builder: (_) => const ProfileScreen())),
          ),
          const SizedBox(width: 8),
        ],
      ),
      bottomNavigationBar: _Footer(family: family, email: session.userEmail),
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            if (session.invitations.isNotEmpty)
              const SliverPadding(
                padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
                sliver: SliverToBoxAdapter(child: InvitationCards()),
              ),
            if (activityNotifier case final notifier?)
              SliverToBoxAdapter(
                child: ValueListenableBuilder(
                  valueListenable: notifier.offerToTurnOn,
                  builder: (context, offer, _) => offer ? NotificationOffer(notifier) : const SizedBox.shrink(),
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              sliver: SliverToBoxAdapter(
                child: Text(
                  'Hallo ${session.displayName}',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.all(16),
              sliver: SliverGrid.builder(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 240,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: 1.1,
                ),
                itemCount: areas.length,
                itemBuilder: (context, index) => _AreaTile(areas[index]),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Offers to turn notifications on, where the browser asks only after a tap; they are
/// on by default everywhere else.
class NotificationOffer extends StatelessWidget {
  const NotificationOffer(this.notifier, {super.key});

  final ActivityNotifier notifier;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Card(
        key: const Key('notification-offer'),
        elevation: 0,
        color: scheme.secondaryContainer,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.notifications_active_outlined, color: scheme.onSecondaryContainer),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Benachrichtigungen einschalten? Dann sagt Kintura Bescheid, wenn es Neues oder eine Nachricht gibt.',
                      style: TextStyle(color: scheme.onSecondaryContainer),
                    ),
                  ),
                ],
              ),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  children: [
                    TextButton(
                      key: const Key('notification-offer-no'),
                      onPressed: () => notifier.answerOffer(turnOn: false),
                      child: const Text('Nicht jetzt'),
                    ),
                    TextButton(
                      key: const Key('notification-offer-yes'),
                      onPressed: () => notifier.answerOffer(turnOn: true),
                      child: const Text('Einschalten'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The open invitations, each to join or to decline. Nobody joins a family by being invited alone.
class InvitationCards extends StatelessWidget {
  const InvitationCards({super.key});

  Future<void> _answer(BuildContext context, Invitation invitation, {required bool accept}) async {
    final session = SessionScope.of(context);
    if (!accept &&
        !await confirm(
          context,
          'Die Einladung von ${invitation.familyName} ablehnen? Du kannst später erneut eingeladen werden.',
          action: 'Ablehnen',
        )) {
      return;
    }
    if (!context.mounted) return;
    await guarded(context, () => session.answerInvitation(invitation, accept: accept));
  }

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final invitation in session.invitations)
          Card(
            key: Key('invitation-${invitation.id}'),
            elevation: 0,
            color: scheme.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.mail_outline, color: scheme.onSecondaryContainer),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Einladung: ${invitation.familyName}',
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(color: scheme.onSecondaryContainer),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Padding(
                    padding: const EdgeInsets.only(left: 36),
                    child: Text(
                      '${invitation.familyType.label} lädt dich ein. Erst wenn du beitrittst, sehen die anderen dich dort.',
                      style: TextStyle(color: scheme.onSecondaryContainer),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Wrap(
                      spacing: 8,
                      children: [
                        TextButton(
                          onPressed: () => _answer(context, invitation, accept: false),
                          child: const Text('Ablehnen'),
                        ),
                        FilledButton(
                          onPressed: () => _answer(context, invitation, accept: true),
                          child: const Text('Beitreten'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// Who is signed in and in which role on the left, the version of the app on the right.
class _Footer extends StatelessWidget {
  const _Footer({required this.family, required this.email});

  final Family family;

  /// Empty for someone without an address of their own.
  final String email;

  @override
  Widget build(BuildContext context) {
    final role = family.type.roleLabel(family.role) + (family.isAdmin ? ', Admin' : '');
    final style = Theme.of(context).textTheme.labelSmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                email.isEmpty ? role : '$email ($role)',
                key: const Key('footer-account'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
            const SizedBox(width: 12),
            const AppVersionText(),
          ],
        ),
      ),
    );
  }
}

class _AreaTile extends StatelessWidget {
  const _AreaTile(this.area);

  final _Area area;

  @override
  Widget build(BuildContext context) {
    // Deriving the colors from a scheme keeps tiles readable in dark mode.
    final colors = ColorScheme.fromSeed(
      seedColor: area.color,
      brightness: Theme.of(context).brightness,
    );
    final text = Theme.of(context).textTheme;
    return Card(
      elevation: 0,
      color: colors.primaryContainer,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: area.comingSoon
            ? null
            : () => Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => area.page)),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(area.icon, size: 36, color: colors.onPrimaryContainer),
                  if (area.showsUnread) ...[
                    const Spacer(),
                    UnreadActivities(background: colors.onPrimaryContainer, foreground: colors.primaryContainer),
                  ],
                  if (area.showsUnreadMessages) ...[
                    const Spacer(),
                    UnreadMessages(background: colors.onPrimaryContainer, foreground: colors.primaryContainer),
                  ],
                  if (area.comingSoon) ...[
                    const Spacer(),
                    Flexible(
                      flex: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: colors.onPrimaryContainer,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          'Kommt bald',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.labelSmall?.copyWith(color: colors.primaryContainer),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const Spacer(),
              Text(
                area.title,
                style: text.titleMedium?.copyWith(
                  color: colors.onPrimaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                area.subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall?.copyWith(color: colors.onPrimaryContainer),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FamilySwitcher extends StatelessWidget {
  const _FamilySwitcher();

  static const _newFamily = '';

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    return PopupMenuButton<String>(
      tooltip: 'Kreis wechseln',
      position: PopupMenuPosition.under,
      onSelected: (id) {
        if (id == _newFamily) {
          showCreateFamilyDialog(context);
        } else {
          guarded(
            context,
            () => session.select(session.families.firstWhere((f) => f.id == id)),
          );
        }
      },
      itemBuilder: (context) => [
        for (final family in session.families)
          CheckedPopupMenuItem(
            value: family.id,
            checked: family.id == session.current?.id,
            child: Row(
              children: [
                Expanded(child: Text(family.name, overflow: TextOverflow.ellipsis)),
                // What others did there since one last looked, as on the tile of Aktuelles.
                if (unreadByCircle.value[family.id] case final count? when count > 0) ...[
                  const SizedBox(width: 12),
                  Badge(
                    key: Key('circle-unread-${family.id}'),
                    label: Text(count > 99 ? '99+' : '$count'),
                    largeSize: 20,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                ],
              ],
            ),
          ),
        // Whoever makes a circle is its admin, and that takes an address.
        if (!session.isManaged) ...[
          const PopupMenuDivider(),
          const PopupMenuItem(
            value: _newFamily,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.add),
              title: Text('Neuer Kreis'),
            ),
          ),
        ],
      ],
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(session.current!.name, overflow: TextOverflow.ellipsis),
          ),
          const Icon(Icons.arrow_drop_down),
        ],
      ),
    );
  }
}

/// Shown when a user no longer belongs to any family.
class _NoFamilyScreen extends StatelessWidget {
  const _NoFamilyScreen();

  @override
  Widget build(BuildContext context) {
    final session = SessionScope.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Kintura'),
        actions: [
          TextButton(onPressed: session.signOut, child: const Text('Abmelden')),
        ],
      ),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (session.invitations.isNotEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 24),
                child: InvitationCards(),
              ),
            const Text('Du gehörst noch zu keinem Kreis.'),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => showCreateFamilyDialog(context),
              child: const Text('Kreis anlegen'),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> showCreateFamilyDialog(BuildContext context) => showDialog(
  context: context,
  builder: (_) => const _CreateFamilyDialog(),
);

class _CreateFamilyDialog extends StatefulWidget {
  const _CreateFamilyDialog();

  @override
  State<_CreateFamilyDialog> createState() => _CreateFamilyDialogState();
}

class _CreateFamilyDialogState extends State<_CreateFamilyDialog> {
  final _name = TextEditingController();
  FamilyType _type = FamilyType.family;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final session = SessionScope.of(context);
    final navigator = Navigator.of(context);
    final ok = await guarded(
      context,
      () => session.createFamily(_name.text.trim(), _type),
    );
    if (ok) navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Neuer Kreis'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FamilyTypeField(
            value: _type,
            onChanged: (type) => setState(() => _type = type),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _name,
            autofocus: true,
            decoration: InputDecoration(labelText: _type.nameLabel),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Abbrechen'),
        ),
        FilledButton(onPressed: _save, child: const Text('Anlegen')),
      ],
    );
  }
}
