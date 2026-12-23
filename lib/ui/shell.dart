import 'actions.dart';
import 'kit.dart';
import 'open_file.dart';
import 'pages.dart';

enum _Tab {
  home('Home', Icons.home_outlined, Icons.home_rounded),
  recent('Recent', Icons.schedule_rounded, Icons.schedule_rounded),
  shared('Shared', Icons.people_outline_rounded, Icons.people_rounded),
  templates('Templates', Icons.dashboard_customize_outlined, Icons.dashboard_customize_rounded),
  trash('Trash', Icons.delete_outline_rounded, Icons.delete_rounded);

  const _Tab(this.label, this.icon, this.activeIcon);
  final String label;
  final IconData icon;
  final IconData activeIcon;
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  _Tab _tab = _Tab.home;
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _open(_Tab t) {
    hideKeyboard();
    setState(() {
      _tab = t;
      _search.clear();
    });
  }

  /// The current page, faded and lifted in when it changes.
  Widget _page() => AnimatedSwitcher(
        duration: motion(context, 260),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeIn,
        transitionBuilder: (child, a) => FadeTransition(
          opacity: a,
          child: SlideTransition(position: Tween(begin: const Offset(0, 0.015), end: Offset.zero).animate(a), child: child),
        ),
        layoutBuilder: (current, previous) => Stack(fit: StackFit.expand, children: [...previous, ?current]),
        child: _pageFor(),
      );

  Widget _pageFor() {
    final query = _search.text.trim();
    if (query.isNotEmpty) {
      return FilesPage(
          key: const ValueKey('search'),
          title: 'Results',
          files: (s) => s.search(query),
          empty: EmptyState(icon: Icons.search_off_rounded, title: 'No files found', message: 'Nothing matches "$query" in file names or contents.'));
    }
    return switch (_tab) {
      _Tab.home => HomePage(onSeeRecent: () => _open(_Tab.recent), onSeeTemplates: () => _open(_Tab.templates)),
      _Tab.recent => FilesPage(
          key: const ValueKey('recent'),
          title: 'Recent',
          showStarred: true,
          files: (s) => s.recent,
          empty: EmptyState(icon: Icons.schedule_rounded, title: 'No files yet', message: 'Create a file or import one from this device.', action: 'Create new', onAction: () => newMenu(context))),
      _Tab.shared => FilesPage(
          key: const ValueKey('shared'),
          title: 'Shared',
          files: (s) => s.shared,
          subtitle: (f) => 'Shared as ${f.shares.last.format} ${timeAgo(f.shares.last.at)}',
          empty: const EmptyState(icon: Icons.people_outline_rounded, title: 'Nothing shared yet', message: 'Files you send to people or apps will be listed here.')),
      _Tab.templates => const TemplatesPage(),
      _Tab.trash => FilesPage(
          key: const ValueKey('trash'),
          title: 'Trash',
          files: (s) => s.trashed,
          subtitle: (f) => 'Deleted ${timeAgo(f.trashedAt!)}',
          trailing: TextButton(
              onPressed: () async {
                final store = StoreScope.read(context);
                final list = store.trashed;
                if (!await confirm(context, 'Empty Trash?', '${list.length} ${list.length == 1 ? 'file' : 'files'} will be deleted forever. This cannot be undone.', 'Empty')) return;
                for (final f in list) {
                  await store.deleteForever(f);
                }
              },
              child: const Text('Empty')),
          empty: const EmptyState(icon: Icons.delete_outline_rounded, title: 'Trash is empty', message: 'Deleted files stay here for 30 days.')),
    };
  }

  Widget _searchField() => TextField(
        controller: _search,
        textInputAction: TextInputAction.search,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(
          hintText: 'Search documents, sheets, presentations',
          prefixIcon: const Icon(Icons.search_rounded),
          suffixIcon: _search.text.isEmpty ? null : IconButton(tooltip: 'Clear', icon: const Icon(Icons.close_rounded), onPressed: () => setState(_search.clear)),
          isDense: true,
        ),
      );

  List<Widget> _topActions(BuildContext context) {
    final store = context.store;
    void push(Widget page) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
    return [
      IconButton(
          tooltip: 'Activity',
          icon: Badge(isLabelVisible: store.unread > 0, label: Text('${store.unread}'), child: const Icon(Icons.notifications_none_rounded)),
          onPressed: () => push(const ActivityPage())),
      Builder(builder: (c) => IconButton(tooltip: 'Back up files', icon: const Icon(Icons.cloud_upload_outlined), onPressed: () => backupFlow(c))),
      Padding(
        padding: const EdgeInsets.only(right: 10, left: 4),
        child: IconButton(
          tooltip: 'Settings',
          onPressed: () => push(const SettingsPage()),
          icon: Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: const BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: Brand.accent)),
            child: store.userName.isEmpty
                ? const Icon(Icons.person_rounded, size: 19, color: Colors.white)
                : Text(store.userName.characters.first.toUpperCase(), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
          ),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) => box.maxWidth >= 760 ? _wide(context, box.maxWidth) : _narrow(context));

  Widget _wide(BuildContext context, double width) {
    Widget item(String label, IconData icon, bool on, VoidCallback tap) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
          // The highlight fades in, and the chosen item's icon nudges right.
          child: AnimatedContainer(
            duration: motion(context, 220),
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
              color: on ? context.colors.primaryContainer : context.colors.primaryContainer.withValues(alpha: 0),
              borderRadius: BorderRadius.circular(Brand.smallRadius),
            ),
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(Brand.smallRadius),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: tap,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Row(children: [
                    AnimatedSlide(
                      offset: Offset(on ? 0.12 : 0, 0),
                      duration: motion(context, 260),
                      curve: Curves.easeOutBack,
                      child: AnimatedScale(
                        scale: on ? 1.1 : 1,
                        duration: motion(context, 260),
                        curve: Curves.easeOutBack,
                        child: Icon(icon, size: 19, color: on ? context.colors.primary : context.colors.onSurfaceVariant),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                        child: Text(label,
                            style: TextStyle(fontSize: 13.5, fontWeight: on ? FontWeight.w700 : FontWeight.w500, color: on ? context.colors.onPrimaryContainer : context.colors.onSurface))),
                  ]),
                ),
              ),
            ),
          ),
        );
    Widget heading(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(22, 14, 16, 4),
          child: Text(text.toUpperCase(),
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, letterSpacing: 1.1, color: context.colors.onSurfaceVariant.withValues(alpha: 0.8))),
        );
    final rail = [
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 2, 10, 8),
        child: _NewButton(onPressed: () => newMenu(context)),
      ),
      for (final t in _Tab.values) ...[
        if (t == _Tab.templates) heading('Library'),
        item(t.label, _tab == t ? t.activeIcon : t.icon, _tab == t && _search.text.isEmpty, () => _open(t)),
        if (t == _Tab.home) item('Import', Icons.file_download_outlined, false, () => importMenu(context)),
      ],
    ];
    final glass = context.colors.surface.withValues(alpha: Theme.of(context).brightness == Brightness.dark ? 0.72 : 0.82);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: AppBackground(
        child: SafeArea(
          child: Column(children: [
            Material(
              color: glass,
              child: Container(
                height: 58,
                decoration: BoxDecoration(border: Border(bottom: BorderSide(color: context.colors.outlineVariant))),
                padding: const EdgeInsets.only(left: 22),
                child: Row(children: [
                  const AppLogo(size: 30),
                  const SizedBox(width: 10),
                  const Text('Document', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, letterSpacing: -0.4)),
                  const Spacer(),
                  SizedBox(width: width > 1000 ? 400 : 280, child: _searchField()),
                  const SizedBox(width: 10),
                  ..._topActions(context),
                ]),
              ),
            ),
            Expanded(
              child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Material(color: glass, child: SizedBox(width: 208, child: ListView(padding: const EdgeInsets.symmetric(vertical: 12), children: rail))),
                VerticalDivider(width: 1, color: context.colors.outlineVariant),
                Expanded(child: _page()),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _narrow(BuildContext context) {
    const bottom = [_Tab.home, _Tab.recent, _Tab.templates];
    final index = bottom.indexOf(_tab);
    return PopScope(
      canPop: _tab == _Tab.home && _search.text.isEmpty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _open(_Tab.home);
      },
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          titleSpacing: 16,
          backgroundColor: context.colors.surface.withValues(alpha: 0.86),
          title: const Row(children: [
            AppLogo(size: 28),
            SizedBox(width: 8),
            Flexible(child: FittedBox(fit: BoxFit.scaleDown, child: Text('Document', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, letterSpacing: -0.4)))),
          ]),
          actions: _topActions(context),
          bottom: PreferredSize(
              preferredSize: const Size.fromHeight(52), child: Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 10), child: _searchField())),
        ),
        body: AppBackground(child: _page()),
        floatingActionButton: _tab == _Tab.home || _tab == _Tab.recent
            ? FloatingActionButton(tooltip: 'Create new', onPressed: () => newMenu(context), child: const Icon(Icons.add_rounded))
            : null,
        bottomNavigationBar: NavigationBar(
          selectedIndex: index < 0 ? 3 : index,
          onDestinationSelected: (i) async {
            if (i < 3) return _open(bottom[i]);
            final v = await pickFrom<Object>(context, 'More', [
              for (final t in [_Tab.shared, _Tab.trash]) MenuEntry<Object>(t, t.label, t.icon, selected: t == _tab),
              const MenuEntry<Object>('open', 'Import a file', Icons.file_download_outlined),
            ]);
            if (v == null || !context.mounted) return;
            if (v is _Tab) {
              _open(v);
            } else {
              await importMenu(context);
            }
          },
          destinations: [
            for (final t in bottom) NavigationDestination(icon: Icon(t.icon), selectedIcon: Icon(t.activeIcon), label: t.label),
            const NavigationDestination(icon: Icon(Icons.menu_rounded), label: 'More'),
          ],
        ),
      ),
    );
  }
}

/// The main way to start a file, at the top of the side bar.
class _NewButton extends StatelessWidget {
  const _NewButton({required this.onPressed});
  final VoidCallback onPressed;
  @override
  Widget build(BuildContext context) => Pressable(
        lift: 2,
        child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: const LinearGradient(colors: Brand.accent),
          borderRadius: BorderRadius.circular(Brand.smallRadius),
          boxShadow: [BoxShadow(color: Brand.teal.withValues(alpha: 0.28), blurRadius: 16, offset: const Offset(0, 6))],
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(Brand.smallRadius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(children: [
                Icon(Icons.add_rounded, color: Colors.white, size: 20),
                SizedBox(width: 10),
                Text('New', style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700)),
              ]),
            ),
          ),
        ),
      ),
      );
}
