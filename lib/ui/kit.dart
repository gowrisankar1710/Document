/// Design system and small shared widgets. The Material library is exported
/// from here so the whole app switches design package in one place.
library;

import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/models.dart';
import '../core/store.dart';
import 'scenery.dart';

export 'package:material_ui/material_ui.dart';
export 'scenery.dart';

class Brand {
  static const navy = Color(0xFF0F172A);
  static const blue = Color(0xFF3B6CF6);
  /// Colours of the VPRC logo: its aqua, and deeper tones of it that white
  /// text can be read on.
  static const aqua = Color(0xFF3CC3E0);
  static const teal = Color(0xFF087F9E);
  static const deep = Color(0xFF065F78);
  static const ink = Color(0xFF155E75);
  static const green = Color(0xFF10B981);
  static const orange = Color(0xFFF97316);
  static const danger = Color(0xFFDC2626);

  /// The font of everything around the files. Files keep their own fonts.
  static const font = 'Inter';

  /// Logo, hero and main buttons.
  static const accent = [Color(0xFF087F9E), Color(0xFF22B5D6)];

  /// Large coloured areas with white text on them.
  static const hero = [Color(0xFF065F78), Color(0xFF0887A8), Color(0xFF2BB8D8)];

  static Color of(FileKind k) => switch (k) {
        FileKind.document => blue,
        FileKind.spreadsheet => const Color(0xFF0E9F6E),
        FileKind.presentation => orange,
      };
  static List<Color> gradient(FileKind k) => switch (k) {
        FileKind.document => const [Color(0xFF3B6CF6), Color(0xFF6A8DFF)],
        FileKind.spreadsheet => const [Color(0xFF0E9F6E), Color(0xFF34D399)],
        FileKind.presentation => const [Color(0xFFF2620F), Color(0xFFFB923C)],
      };
  static IconData icon(FileKind k) => switch (k) {
        FileKind.document => Icons.description_rounded,
        FileKind.spreadsheet => Icons.bar_chart_rounded,
        FileKind.presentation => Icons.slideshow_rounded,
      };

  /// Corner radii, so cards, fields and buttons match.
  static const radius = 16.0, smallRadius = 12.0;

  static ThemeData theme(Brightness b) {
    final dark = b == Brightness.dark;
    final scheme = ColorScheme.fromSeed(seedColor: teal, brightness: b).copyWith(
      primary: dark ? const Color(0xFF5FD4EC) : teal,
      onPrimary: dark ? const Color(0xFF04303C) : Colors.white,
      primaryContainer: dark ? const Color(0xFF0B4A5C) : const Color(0xFFDDF4FA),
      onPrimaryContainer: dark ? const Color(0xFFCFF3FB) : deep,
      secondary: dark ? aqua : ink,
      surface: dark ? const Color(0xFF10212A) : Colors.white,
      onSurface: dark ? const Color(0xFFE4F1F5) : navy,
      onSurfaceVariant: dark ? const Color(0xFF93AAB3) : const Color(0xFF55707A),
      surfaceContainerLowest: dark ? const Color(0xFF0B1A21) : const Color(0xFFFCFEFE),
      surfaceContainerLow: dark ? const Color(0xFF132630) : const Color(0xFFF6FBFC),
      surfaceContainer: dark ? const Color(0xFF172C37) : const Color(0xFFF0F7F9),
      surfaceContainerHigh: dark ? const Color(0xFF1B323E) : const Color(0xFFE9F3F6),
      surfaceContainerHighest: dark ? const Color(0xFF213B48) : const Color(0xFFE3F5FA),
      outline: dark ? const Color(0xFF3F5A66) : const Color(0xFFC3D5DC),
      outlineVariant: dark ? const Color(0xFF203743) : const Color(0xFFE1ECF0),
      error: dark ? const Color(0xFFFCA5A5) : danger,
    );
    final base = ThemeData(useMaterial3: true, brightness: b, fontFamily: font);
    final text = base.textTheme
        .copyWith(
          displaySmall: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800, letterSpacing: -0.7, height: 1.15),
          headlineMedium: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, letterSpacing: -0.5, height: 1.2),
          headlineSmall: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700, letterSpacing: -0.4, height: 1.25),
          titleLarge: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, letterSpacing: -0.3),
          titleMedium: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, letterSpacing: -0.1),
          titleSmall: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
          bodyLarge: const TextStyle(fontSize: 15, height: 1.45),
          bodyMedium: const TextStyle(fontSize: 13.5, height: 1.4),
          bodySmall: const TextStyle(fontSize: 12, height: 1.35),
          labelLarge: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, letterSpacing: 0.1),
        )
        .apply(fontFamily: font, bodyColor: scheme.onSurface, displayColor: scheme.onSurface);
    final round = RoundedRectangleBorder(borderRadius: BorderRadius.circular(smallRadius));
    const buttonPadding = EdgeInsets.symmetric(horizontal: 16, vertical: 10);
    const buttonText = TextStyle(fontFamily: font, fontSize: 13.5, fontWeight: FontWeight.w600, letterSpacing: 0.1);
    OutlineInputBorder field(Color c, [double w = 1]) =>
        OutlineInputBorder(borderRadius: BorderRadius.circular(smallRadius), borderSide: BorderSide(color: c, width: w));
    return base.copyWith(
      colorScheme: scheme,
      textTheme: text,
      primaryTextTheme: text,
      scaffoldBackgroundColor: dark ? const Color(0xFF0A171E) : const Color(0xFFF7FBFC),
      dividerColor: scheme.outlineVariant,
      dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 1, space: 1),
      splashFactory: InkSparkle.splashFactory,
      // Compact on computers, roomy enough for fingers on phones and tablets.
      visualDensity: VisualDensity.adaptivePlatformDensity,
      appBarTheme: AppBarThemeData(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        shape: Border(bottom: BorderSide(color: scheme.outlineVariant)),
        toolbarHeight: 52,
        titleTextStyle: TextStyle(fontFamily: font, color: scheme.onSurface, fontSize: 16.5, fontWeight: FontWeight.w700, letterSpacing: -0.2),
      ),
      cardTheme: CardThemeData(
        color: scheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius), side: BorderSide(color: scheme.outlineVariant)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
            backgroundColor: scheme.primary, foregroundColor: scheme.onPrimary, padding: buttonPadding, textStyle: buttonText, shape: round, elevation: 0),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
            backgroundColor: scheme.surface, foregroundColor: scheme.primary, padding: buttonPadding, textStyle: buttonText, shape: round, elevation: 0),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
            foregroundColor: scheme.onSurface, padding: buttonPadding, textStyle: buttonText, shape: round, side: BorderSide(color: scheme.outline)),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
            foregroundColor: scheme.primary, textStyle: buttonText, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), shape: round),
      ),
      iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(shape: round)),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        elevation: 2,
        highlightElevation: 4,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      ),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: dark ? const Color(0xFF142731) : const Color(0xFFF5FAFB),
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        hintStyle: TextStyle(fontFamily: font, color: scheme.onSurfaceVariant.withValues(alpha: 0.8)),
        labelStyle: TextStyle(fontFamily: font, color: scheme.onSurfaceVariant),
        border: field(scheme.outlineVariant),
        enabledBorder: field(scheme.outlineVariant),
        focusedBorder: field(scheme.primary, 1.6),
        errorBorder: field(scheme.error),
        focusedErrorBorder: field(scheme.error, 1.6),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: scheme.surface,
        selectedColor: scheme.primaryContainer,
        side: BorderSide(color: scheme.outlineVariant),
        labelStyle: TextStyle(fontFamily: font, fontSize: 12.5, fontWeight: FontWeight.w500, color: scheme.onSurface),
        secondaryLabelStyle: TextStyle(fontFamily: font, fontSize: 12.5, fontWeight: FontWeight.w600, color: scheme.onPrimaryContainer),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        showCheckmark: false,
      ),
      listTileTheme: ListTileThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(smallRadius)),
        iconColor: scheme.onSurfaceVariant,
        titleTextStyle: TextStyle(fontFamily: font, fontSize: 14, fontWeight: FontWeight.w500, color: scheme.onSurface),
        subtitleTextStyle: TextStyle(fontFamily: font, fontSize: 12.5, color: scheme.onSurfaceVariant),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        titleTextStyle: TextStyle(fontFamily: font, fontSize: 17, fontWeight: FontWeight.w700, letterSpacing: -0.2, color: scheme.onSurface),
        contentTextStyle: TextStyle(fontFamily: font, fontSize: 13.5, height: 1.45, color: scheme.onSurfaceVariant),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        dragHandleColor: scheme.outline,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: scheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(smallRadius), side: BorderSide(color: scheme.outlineVariant)),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: scheme.primaryContainer,
        elevation: 0,
        height: 62,
        labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
            fontFamily: font,
            fontSize: 12,
            fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
            color: s.contains(WidgetState.selected) ? scheme.primary : scheme.onSurfaceVariant)),
        iconTheme: WidgetStateProperty.resolveWith(
            (s) => IconThemeData(color: s.contains(WidgetState.selected) ? scheme.primary : scheme.onSurfaceVariant)),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(color: dark ? const Color(0xFFE4F1F5) : navy, borderRadius: BorderRadius.circular(8)),
        textStyle: TextStyle(fontFamily: font, fontSize: 12, color: dark ? navy : Colors.white),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: dark ? const Color(0xFFE4F1F5) : navy,
        contentTextStyle: TextStyle(fontFamily: font, fontSize: 14, color: dark ? navy : Colors.white),
        actionTextColor: dark ? teal : aqua,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(smallRadius)),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: scheme.primary),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : null),
        trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? scheme.primary : null),
      ),
      badgeTheme: const BadgeThemeData(backgroundColor: danger),
      // iPhones and iPads keep their own slide, which goes with swiping back.
      pageTransitionsTheme: const PageTransitionsTheme(builders: {
        TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        TargetPlatform.android: LiftPageTransitions(),
        TargetPlatform.macOS: LiftPageTransitions(),
        TargetPlatform.windows: LiftPageTransitions(),
        TargetPlatform.linux: LiftPageTransitions(),
        TargetPlatform.fuchsia: LiftPageTransitions(),
      }),
    );
  }
}

/// A new screen fades in while rising a little; the one beneath it sinks back.
class LiftPageTransitions extends PageTransitionsBuilder {
  const LiftPageTransitions();

  static final _enter = CurveTween(curve: Curves.easeOutCubic);
  static final _rise = Tween(begin: const Offset(0, 0.035), end: Offset.zero).chain(_enter);
  static final _grow = Tween(begin: 0.985, end: 1.0).chain(_enter);
  static final _sink = Tween(begin: 1.0, end: 0.97).chain(CurveTween(curve: Curves.easeOutCubic));
  static final _dim = Tween(begin: 1.0, end: 0.6).chain(CurveTween(curve: Curves.easeOut));

  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return child;
    return FadeTransition(
      opacity: secondaryAnimation.drive(_dim),
      child: ScaleTransition(
        scale: secondaryAnimation.drive(_sink),
        child: FadeTransition(
          opacity: animation.drive(_enter),
          child: SlideTransition(
            position: animation.drive(_rise),
            child: ScaleTransition(scale: animation.drive(_grow), child: child),
          ),
        ),
      ),
    );
  }
}

/// [showDialog], with the dialog growing into place as it fades in.
Future<T?> popDialog<T>({required BuildContext context, required WidgetBuilder builder, bool barrierDismissible = true}) => showDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      animationStyle: AnimationStyle(duration: motion(context, 240), reverseDuration: motion(context, 150)),
      builder: (_) => _PopIn(child: Builder(builder: builder)),
    );

class _PopIn extends StatelessWidget {
  const _PopIn({required this.child});
  final Widget child;
  static final _grow = Tween(begin: 0.9, end: 1.0).chain(CurveTween(curve: Curves.easeOutBack));
  static final _rise = Tween(begin: const Offset(0, 0.03), end: Offset.zero).chain(CurveTween(curve: Curves.easeOutCubic));

  @override
  Widget build(BuildContext context) {
    final a = ModalRoute.of(context)?.animation;
    if (a == null) return child;
    return SlideTransition(position: a.drive(_rise), child: ScaleTransition(scale: a.drive(_grow), child: child));
  }
}

/// Shrinks a little under the finger or pointer, and lifts by [lift] pixels
/// while a mouse is over it. The child keeps handling the taps.
class Pressable extends StatefulWidget {
  const Pressable({super.key, required this.child, this.scale = 0.97, this.lift = 0});
  final Widget child;
  final double scale;
  final double lift;
  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _down = false, _hover = false;

  void _press(bool v) {
    if (v != _down) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: Listener(
          onPointerDown: (_) => _press(true),
          onPointerUp: (_) => _press(false),
          onPointerCancel: (_) => _press(false),
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: _hover && !_down ? widget.lift : 0),
            duration: motion(context, 200),
            curve: Curves.easeOutCubic,
            child: AnimatedScale(
              scale: _down ? widget.scale : 1,
              duration: motion(context, _down ? 90 : 220),
              curve: _down ? Curves.easeOut : Curves.easeOutBack,
              child: widget.child,
            ),
            builder: (context, y, child) => Transform.translate(offset: Offset(0, -y), child: child),
          ),
        ),
      );
}

extension ContextX on BuildContext {
  ColorScheme get colors => Theme.of(this).colorScheme;
  WorkspaceStore get store => StoreScope.of(this);

  void toast(String message, {String? action, VoidCallback? onAction}) {
    ScaffoldMessenger.of(this)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text(message),
          // By default a message with a button never closes by itself. It only
          // stays for people who use a screen reader and need more time.
          persist: action != null && MediaQuery.accessibleNavigationOf(this),
          duration: Duration(seconds: action == null ? 4 : 6),
          showCloseIcon: action != null,
          action: action == null ? null : SnackBarAction(label: action, onPressed: onAction ?? () {})));
  }
}

class StoreScope extends InheritedNotifier<WorkspaceStore> {
  const StoreScope({super.key, required WorkspaceStore store, required super.child}) : super(notifier: store);
  static WorkspaceStore of(BuildContext c) => c.dependOnInheritedWidgetOfExactType<StoreScope>()!.notifier!;

  /// Use in callbacks and initState, where no rebuild is wanted.
  static WorkspaceStore read(BuildContext c) => c.getInheritedWidgetOfExactType<StoreScope>()!.notifier!;
}

class KindIcon extends StatelessWidget {
  const KindIcon(this.kind, {super.key, this.size = 40});
  final FileKind kind;
  final double size;
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
            gradient: LinearGradient(colors: Brand.gradient(kind)), borderRadius: BorderRadius.circular(size * 0.26)),
        child: Icon(Brand.icon(kind), color: Colors.white, size: size * 0.58),
      );
}

class AppLogo extends StatelessWidget {
  const AppLogo({super.key, this.size = 36});
  final double size;
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: Brand.accent),
          borderRadius: BorderRadius.circular(size * 0.28),
          boxShadow: [BoxShadow(color: Brand.teal.withValues(alpha: 0.28), blurRadius: size * 0.4, offset: Offset(0, size * 0.12))],
        ),
        child: Icon(Icons.description_rounded, color: Colors.white, size: size * 0.58),
      );
}

class Panel extends StatelessWidget {
  const Panel({super.key, required this.child, this.padding = const EdgeInsets.all(16)});
  final Widget child;
  final EdgeInsets padding;
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Brand.radius),
        boxShadow: dark ? null : [BoxShadow(color: const Color(0xFF1E2A5A).withValues(alpha: 0.05), blurRadius: 24, offset: const Offset(0, 8))],
      ),
      child: Material(
        color: context.colors.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Brand.radius), side: BorderSide(color: context.colors.outlineVariant)),
        clipBehavior: Clip.antiAlias,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, required this.message, this.action, this.onAction});
  final IconData icon;
  final String title;
  final String message;
  final String? action;
  final VoidCallback? onAction;
  @override
  Widget build(BuildContext context) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Reveal(
                child: Floating(
                  distance: 5,
                  child: Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      color: context.colors.primaryContainer,
                      borderRadius: BorderRadius.circular(18),
                      boxShadow: [BoxShadow(color: context.colors.primary.withValues(alpha: 0.18), blurRadius: 18, offset: const Offset(0, 8))],
                    ),
                    child: Icon(icon, size: 28, color: context.colors.primary),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Reveal(order: 1, child: Text(title, style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center)),
              const SizedBox(height: 8),
              Reveal(
                  order: 2,
                  child: Text(message, style: TextStyle(fontSize: 13.5, height: 1.45, color: context.colors.onSurfaceVariant), textAlign: TextAlign.center)),
              if (action != null) ...[
                const SizedBox(height: 16),
                Reveal(order: 3, child: Pressable(child: FilledButton(onPressed: onAction, child: Text(action!)))),
              ],
            ]),
          ),
        ),
      );
}

/// Large title of a page, with an optional line under it.
class PageTitle extends StatelessWidget {
  const PageTitle(this.title, {super.key, this.subtitle});
  final String title;
  final String? subtitle;
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.headlineSmall),
        if (subtitle != null) ...[
          const SizedBox(height: 4),
          Text(subtitle!, style: TextStyle(fontSize: 14, color: context.colors.onSurfaceVariant)),
        ],
      ]);
}

/// Compact toolbar toggle used by all editors.
class ToolButton extends StatelessWidget {
  const ToolButton(this.icon, this.tooltip, this.onPressed, {super.key, this.active = false, this.color});
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;
  final Color? color;
  @override
  Widget build(BuildContext context) => IconButton(
        icon: Icon(icon, size: 22),
        tooltip: tooltip,
        onPressed: onPressed,
        color: color ?? (active ? context.colors.primary : context.colors.onSurface),
        style: IconButton.styleFrom(
          backgroundColor: active ? context.colors.surfaceContainerHighest : null,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      );
}

class ToolDivider extends StatelessWidget {
  const ToolDivider({super.key});
  @override
  Widget build(BuildContext context) =>
      Container(width: 1, height: 24, margin: const EdgeInsets.symmetric(horizontal: 4), color: context.colors.outlineVariant);
}

/// Horizontally scrolling toolbar docked above the keyboard.
class ToolStrip extends StatelessWidget {
  const ToolStrip({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Material(
        color: context.colors.surface,
        child: Container(
          height: 52,
          decoration: BoxDecoration(border: Border(top: BorderSide(color: context.colors.outlineVariant))),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(children: children),
          ),
        ),
      );
}

String timeAgo(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes} ${d.inMinutes == 1 ? 'min' : 'mins'} ago';
  if (d.inHours < 24) return '${d.inHours} ${d.inHours == 1 ? 'hour' : 'hours'} ago';
  if (d.inDays == 1) return 'yesterday';
  if (d.inDays < 7) return '${d.inDays} days ago';
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${t.day} ${m[t.month - 1]} ${t.year}';
}

class _PromptDialog extends StatefulWidget {
  const _PromptDialog(this.title, this.initial, this.hint, this.action, this.lines, this.obscure);
  final String title;
  final String initial;
  final String hint;
  final String action;
  final int lines;
  final bool obscure;
  @override
  State<_PromptDialog> createState() => _PromptDialogState();
}

class _PromptDialogState extends State<_PromptDialog> {
  late final _text = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);
  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: _text,
            autofocus: true,
            obscureText: widget.obscure,
            minLines: widget.obscure ? null : widget.lines,
            maxLines: widget.obscure ? 1 : (widget.lines == 1 ? 1 : widget.lines + 6),
            decoration: InputDecoration(hintText: widget.hint),
            onSubmitted: widget.lines == 1 ? (v) => Navigator.pop(context, v) : null,
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, _text.text), child: Text(widget.action)),
        ],
      );
}

/// Asks for text. Returns null when cancelled.
Future<String?> askText(BuildContext context, String title,
        {String initial = '', String hint = '', String action = 'Save', int lines = 1, bool obscure = false}) =>
    popDialog<String>(context: context, builder: (_) => _PromptDialog(title, initial, hint, action, lines, obscure));

Future<bool> confirm(BuildContext context, String title, String message, String action) async =>
    await popDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Brand.danger, foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(c, true),
              child: Text(action)),
        ],
      ),
    ) ??
    false;

class MenuEntry<T> {
  const MenuEntry(this.value, this.label, this.icon, {this.danger = false, this.selected = false, this.hint});
  final T value;
  final String label;
  final IconData? icon;
  final bool danger;
  final bool selected;

  /// Keyboard shortcut shown in pop-up menus.
  final String? hint;
}

/// Compact menu at the pointer, for right clicks. A null entry is a divider.
Future<T?> popupMenu<T>(BuildContext context, Offset at, List<MenuEntry<T>?> entries) {
  final size = (Overlay.of(context).context.findRenderObject()! as RenderBox).size;
  return showMenu<T>(
    context: context,
    position: RelativeRect.fromLTRB(at.dx, at.dy, size.width - at.dx, size.height - at.dy),
    items: [
      for (final e in entries)
        if (e == null)
          const PopupMenuDivider(height: 8)
        else
          PopupMenuItem<T>(
            value: e.value,
            height: 34,
            child: Row(children: [
              Icon(e.icon, size: 18, color: e.danger ? Brand.danger : context.colors.onSurfaceVariant),
              const SizedBox(width: 12),
              Expanded(child: Text(e.label, style: TextStyle(fontSize: 14, color: e.danger ? Brand.danger : null))),
              if (e.hint != null) Text(e.hint!, style: TextStyle(fontSize: 12, color: context.colors.onSurfaceVariant)),
            ]),
          ),
    ],
  );
}

/// Bottom sheet with a list of actions. Works the same on phone and tablet.
Future<T?> pickFrom<T>(BuildContext context, String title, List<MenuEntry<T>> entries) => showModalBottomSheet<T>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: BoxConstraints(maxWidth: 560, maxHeight: MediaQuery.sizeOf(context).height * 0.8),
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(title, style: Theme.of(c).textTheme.titleMedium?.copyWith(fontSize: 17, fontWeight: FontWeight.w700))),
          Flexible(
            child: ListView(shrinkWrap: true, children: [
              for (final e in entries)
                ListTile(
                  leading: e.icon == null ? null : Icon(e.icon, color: e.danger ? Brand.danger : c.colors.onSurfaceVariant),
                  title: Text(e.label, style: TextStyle(color: e.danger ? Brand.danger : null)),
                  trailing: e.selected ? Icon(Icons.check_rounded, color: c.colors.primary) : null,
                  onTap: () => Navigator.pop(c, e.value),
                ),
            ]),
          ),
        ]),
      ),
    );

const paletteColors = <int>[
  0xFF000000, 0xFF0B1B4A, 0xFF5A6684, 0xFF9AA5BD, 0xFFD5DCEB, 0xFFFFFFFF, //
  0xFFD93A3F, 0xFFFF8A2B, 0xFFF5B700, 0xFF12A56F, 0xFF16A3C7, 0xFF2F6BFF, //
  0xFF7A5AF8, 0xFFD6409F, 0xFF8D5A3B, 0xFFFFDAD6, 0xFFFFE3C7, 0xFFFFF2B8, //
  0xFFD7F3E5, 0xFFD3F1F8, 0xFFDCE8FF, 0xFFE8E1FF, 0xFFFBDCEE, 0xFFF1F4FA,
];

/// Returns (picked, colour). A null colour with picked true means "none".
Future<(bool, int?)> pickColor(BuildContext context, String title, {int? current, bool allowNone = true}) async {
  final v = await showModalBottomSheet<int>(
    context: context,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 560),
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600))),
            if (allowNone) TextButton(onPressed: () => Navigator.pop(c, -1), child: const Text('None')),
          ]),
          const SizedBox(height: 12),
          Wrap(spacing: 10, runSpacing: 10, children: [
            for (final p in paletteColors)
              Semantics(
                button: true,
                label: 'Colour ${p.toRadixString(16).substring(2)}',
                child: InkWell(
                  onTap: () => Navigator.pop(c, p),
                  borderRadius: BorderRadius.circular(22),
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: Color(p),
                      shape: BoxShape.circle,
                      border: Border.all(
                          color: p == current ? c.colors.primary : c.colors.outlineVariant, width: p == current ? 3 : 1),
                    ),
                  ),
                ),
              ),
          ]),
        ]),
      ),
    ),
  );
  if (v == null) return (false, null);
  return (true, v == -1 ? null : v);
}

/// Editor app bar: editable file name, save state, undo and redo.
class EditorBar extends StatelessWidget implements PreferredSizeWidget {
  const EditorBar({super.key, required this.session, required this.actions});
  final EditorSession<dynamic> session;
  final List<Widget> actions;
  @override
  Size get preferredSize => const Size.fromHeight(54);

  @override
  Widget build(BuildContext context) => AppBar(
        toolbarHeight: 54,
        titleSpacing: 0,
        title: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () async {
            final n = await askText(context, 'Rename file', initial: session.file.name);
            if (n != null) await session.store.rename(session.file, n);
          },
          child: ListenableBuilder(
            listenable: Listenable.merge([session, session.store]),
            builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(session.file.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16)),
              Text(session.saveError != null ? 'Not saved: ${session.saveError}' : session.saving ? 'Saving...' : 'Saved on this device',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w400,
                      color: session.saveError != null ? Brand.danger : context.colors.onSurfaceVariant)),
            ]),
          ),
        ),
        actions: [
          ListenableBuilder(
            listenable: session,
            builder: (context, _) => Row(mainAxisSize: MainAxisSize.min, children: [
              IconButton(tooltip: 'Undo', icon: const Icon(Icons.undo_rounded), onPressed: session.canUndo ? session.undo : null),
              IconButton(tooltip: 'Redo', icon: const Icon(Icons.redo_rounded), onPressed: session.canRedo ? session.redo : null),
            ]),
          ),
          ...actions,
        ],
      );
}

bool get isApple => defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS;
bool get isDesktop => const {TargetPlatform.macOS, TargetPlatform.windows, TargetPlatform.linux}.contains(defaultTargetPlatform);

/// Label of a shortcut, such as ⌘C or Ctrl+C.
String shortcut(String key, {bool shift = false}) => isApple ? '${shift ? '⇧' : ''}⌘$key' : 'Ctrl+${shift ? 'Shift+' : ''}$key';

/// The character a key press types, or null for control keys.
String? typedCharacter(KeyEvent e) {
  final c = e.character;
  if (c == null || c.isEmpty) return null;
  final u = c.codeUnitAt(0);
  // Function keys can arrive as private-use characters on macOS.
  return u < 32 || u == 127 || (u >= 0xF700 && u <= 0xF8FF) ? null : c;
}

/// A pop-up at the pointer, or a bottom sheet when there is no pointer.
Future<T?> chooseFrom<T>(BuildContext context, String title, List<MenuEntry<T>?> entries, [Offset? at]) =>
    at == null ? pickFrom<T>(context, title, entries.nonNulls.toList()) : popupMenu<T>(context, at, entries);

void hideKeyboard() {
  FocusManager.instance.primaryFocus?.unfocus();
  SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
}

// ------------------------------------------------------------------ motion

/// How long a movement takes, or no time when the person asked for less motion.
Duration motion(BuildContext context, int ms) => MediaQuery.maybeDisableAnimationsOf(context) ?? false ? Duration.zero : Duration(milliseconds: ms);

/// Fades and slides its child up into place the first time it is shown.
/// [order] staggers several of them, one after another.
class Reveal extends StatelessWidget {
  const Reveal({super.key, required this.child, this.order = 0, this.distance = 18});
  final Widget child;
  final int order;
  final double distance;

  @override
  Widget build(BuildContext context) {
    final total = motion(context, 380 + order * 70);
    if (total == Duration.zero) return child;
    final start = (order * 70) / total.inMilliseconds;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: total,
      curve: Interval(start.clamp(0, 0.9), 1, curve: Curves.easeOutCubic),
      child: child,
      builder: (context, v, child) => Opacity(opacity: v, child: Transform.translate(offset: Offset(0, (1 - v) * distance), child: child)),
    );
  }
}

// ---------------------------------------------------------------- artwork

/// A light drawing of a file of [kind]: a page of text, a sheet with a chart,
/// or a stack of slides. Used behind cards; it carries no information.
class KindArt extends StatelessWidget {
  const KindArt(this.kind, {super.key, this.color});
  final FileKind kind;
  final Color? color;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: CustomPaint(
          painter: _KindArtPainter(kind, color ?? Brand.of(kind), Theme.of(context).brightness == Brightness.dark),
        ),
      );
}

class _KindArtPainter extends CustomPainter {
  _KindArtPainter(this.kind, this.color, this.dark);
  final FileKind kind;
  final Color color;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    Paint fill(double a) => Paint()..color = color.withValues(alpha: a);
    final line = Paint()
      ..color = color.withValues(alpha: 0.32)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    final paper = Paint()..color = (dark ? Colors.white : Colors.white).withValues(alpha: dark ? 0.06 : 0.75);
    RRect card(Rect r, [double radius = 8]) => RRect.fromRectAndRadius(r, Radius.circular(radius));
    void sheet(Rect r) {
      canvas
        ..drawRRect(card(r), paper)
        ..drawRRect(card(r), line);
    }

    void bar(double x, double y, double width, double height, double a) => canvas.drawRRect(card(Rect.fromLTWH(x, y, width, height), height / 2), fill(a));

    switch (kind) {
      case FileKind.document:
        // A page behind and one in front, with a heading and lines of text.
        sheet(Rect.fromLTWH(w * 0.22, h * 0.02, w * 0.62, h * 0.9));
        final page = Rect.fromLTWH(w * 0.08, h * 0.1, w * 0.62, h * 0.9);
        sheet(page);
        bar(page.left + 12, page.top + 14, page.width * 0.55, 7, 0.5);
        for (var i = 0; i < 6; i++) {
          bar(page.left + 12, page.top + 32 + i * 11, page.width * (i % 3 == 2 ? 0.45 : 0.72), 4, 0.22);
        }
      case FileKind.spreadsheet:
        final grid = Rect.fromLTWH(w * 0.04, h * 0.08, w * 0.78, h * 0.86);
        sheet(grid);
        final thin = Paint()
          ..color = color.withValues(alpha: 0.18)
          ..strokeWidth = 1;
        for (var i = 1; i < 4; i++) {
          final x = grid.left + grid.width * i / 4;
          canvas.drawLine(Offset(x, grid.top), Offset(x, grid.bottom), thin);
        }
        for (var i = 1; i < 6; i++) {
          final y = grid.top + grid.height * i / 6;
          canvas.drawLine(Offset(grid.left, y), Offset(grid.right, y), thin);
        }
        canvas.drawRect(Rect.fromLTWH(grid.left, grid.top, grid.width, grid.height / 6), fill(0.16));
        // A rising bar chart in front.
        const heights = [0.3, 0.48, 0.4, 0.66, 0.82];
        for (final (i, f) in heights.indexed) {
          final bw = w * 0.07, x = w * 0.42 + i * (bw + 5), bh = h * 0.62 * f;
          canvas.drawRRect(RRect.fromRectAndCorners(Rect.fromLTWH(x, h * 0.92 - bh, bw, bh), topLeft: const Radius.circular(3), topRight: const Radius.circular(3)),
              fill(0.25 + i * 0.1));
        }
      case FileKind.presentation:
        // Two slides behind, the front one with a title, a chart and points.
        sheet(Rect.fromLTWH(w * 0.3, h * 0.04, w * 0.62, h * 0.48));
        sheet(Rect.fromLTWH(w * 0.18, h * 0.2, w * 0.62, h * 0.48));
        final slide = Rect.fromLTWH(w * 0.04, h * 0.38, w * 0.66, h * 0.56);
        sheet(slide);
        bar(slide.left + 10, slide.top + 10, slide.width * 0.5, 6, 0.5);
        final c = Offset(slide.left + slide.width * 0.28, slide.top + slide.height * 0.62);
        final r = slide.height * 0.26;
        canvas
          ..drawCircle(c, r, fill(0.18))
          ..drawArc(Rect.fromCircle(center: c, radius: r), -1.57, 2.2, true, fill(0.45));
        for (var i = 0; i < 3; i++) {
          bar(slide.left + slide.width * 0.55, slide.top + slide.height * 0.42 + i * 9, slide.width * 0.33, 4, 0.25);
        }
    }
  }

  @override
  bool shouldRepaint(_KindArtPainter old) => old.kind != kind || old.color != color || old.dark != dark;
}
