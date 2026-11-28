import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/service/apple_native_shell_service.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/horizontal_safe_area.dart';

/// App-wide [AppBar] wrapper that adapts Apple chrome cleanly:
/// - On iPhone Duo in Apple Visual Style (`shouldPlaceBackButtonOnRight`), moves
///   any back button (auto-implied or explicit) from the left `leading` slot to
///   the right `actions` slot so it sits cleanly on the thumb side.
/// - On iOS with Apple native controls active, renders implied back buttons
///   via [EHAppleIconButton] (backed by UIKit `UIButton`).
class EHAppBar extends StatelessWidget implements PreferredSizeWidget {
  const EHAppBar({
    super.key,
    this.leading,
    this.automaticallyImplyLeading = true,
    this.title,
    this.actions,
    this.flexibleSpace,
    this.bottom,
    this.elevation,
    this.scrolledUnderElevation,
    this.notificationPredicate = defaultScrollNotificationPredicate,
    this.shadowColor,
    this.surfaceTintColor,
    this.shape,
    this.backgroundColor,
    this.foregroundColor,
    this.iconTheme,
    this.actionsIconTheme,
    this.primary = true,
    this.centerTitle,
    this.excludeHeaderSemantics = false,
    this.titleSpacing,
    this.toolbarOpacity = 1.0,
    this.bottomOpacity = 1.0,
    this.toolbarHeight,
    this.leadingWidth,
    this.toolbarTextStyle,
    this.titleTextStyle,
    this.systemOverlayStyle,
    this.forceMaterialTransparency = false,
    this.clipBehavior,
    this.useDefaultSemanticsOrder = true,
  });

  final Widget? leading;
  final bool automaticallyImplyLeading;
  final Widget? title;
  final List<Widget>? actions;
  final Widget? flexibleSpace;
  final PreferredSizeWidget? bottom;
  final double? elevation;
  final double? scrolledUnderElevation;
  final ScrollNotificationPredicate notificationPredicate;
  final Color? shadowColor;
  final Color? surfaceTintColor;
  final ShapeBorder? shape;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final IconThemeData? iconTheme;
  final IconThemeData? actionsIconTheme;
  final bool primary;
  final bool? centerTitle;
  final bool excludeHeaderSemantics;
  final double? titleSpacing;
  final double toolbarOpacity;
  final double bottomOpacity;
  final double? toolbarHeight;
  final double? leadingWidth;
  final TextStyle? toolbarTextStyle;
  final TextStyle? titleTextStyle;
  final SystemUiOverlayStyle? systemOverlayStyle;
  final bool forceMaterialTransparency;
  final Clip? clipBehavior;
  final bool useDefaultSemanticsOrder;

  @override
  Size get preferredSize => Size.fromHeight(
        (toolbarHeight ?? kToolbarHeight) + (bottom?.preferredSize.height ?? 0),
      );

  /// Returns true when the back button belongs on the right side of the AppBar
  /// (Apple Visual Style active on an iPhone Duo vertical-bar viewport).
  static bool shouldPlaceBackButtonOnRight(BuildContext context) {
    return ThemeConfig.isApple && HorizontalSafeArea.hasVerticalBar(context);
  }

  static Widget? _unwrapBackButtonWidget(Widget widget) {
    if (widget is BackButton || widget is CupertinoNavigationBarBackButton) {
      return widget;
    }
    if (widget is EHAppleIconButton && widget.icon is Icon) {
      final IconData? data = (widget.icon as Icon).icon;
      if (data == CupertinoIcons.back ||
          data == CupertinoIcons.chevron_back ||
          data == Icons.arrow_back ||
          data == Icons.arrow_back_ios ||
          data == Icons.arrow_back_ios_new) {
        return widget;
      }
    }
    if (widget is Padding) {
      return _unwrapBackButtonWidget(widget.child ?? const SizedBox.shrink());
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final bool placeBackRight = shouldPlaceBackButtonOnRight(context);
    final ScaffoldState? scaffold = Scaffold.maybeOf(context);
    final bool hasDrawer = scaffold?.hasDrawer ?? false;
    final ModalRoute<dynamic>? parentRoute = ModalRoute.of(context);
    final bool impliesDismissal = parentRoute?.impliesAppBarDismissal ?? false;
    final bool useCloseButton =
        parentRoute is PageRoute<dynamic> && parentRoute.fullscreenDialog;

    Widget? effectiveLeading = leading;
    bool effectiveAutomaticallyImplyLeading = automaticallyImplyLeading;
    double? effectiveLeadingWidth = leadingWidth;
    List<Widget>? effectiveActions = actions;

    Widget buildAppleBackButton({Color? colorOverride}) {
      final Color? tint = colorOverride ?? foregroundColor ?? iconTheme?.color;
      return EHAppleIconButton(
        key: const ValueKey<String>('eh-appbar-back-button'),
        icon: Icon(
          useCloseButton ? CupertinoIcons.clear : CupertinoIcons.back,
        ),
        color: tint,
        tooltip: useCloseButton
            ? MaterialLocalizations.of(context).closeButtonTooltip
            : MaterialLocalizations.of(context).backButtonTooltip,
        onPressed: () => Navigator.maybePop(context),
      );
    }

    if (placeBackRight) {
      if (leading != null) {
        final Widget? unwrappedBack = _unwrapBackButtonWidget(leading!);
        if (unwrappedBack != null) {
          Widget rightBack = unwrappedBack;
          if (unwrappedBack is BackButton && ThemeConfig.isApple) {
            rightBack = EHAppleIconButton(
              key: const ValueKey<String>('eh-appbar-back-button'),
              icon: const Icon(CupertinoIcons.back),
              color: unwrappedBack.color ?? foregroundColor ?? iconTheme?.color,
              tooltip: MaterialLocalizations.of(context).backButtonTooltip,
              onPressed: unwrappedBack.onPressed ??
                  () => Navigator.maybePop(context),
            );
          }
          effectiveLeading = null;
          effectiveLeadingWidth = null;
          effectiveAutomaticallyImplyLeading = false;
          effectiveActions = <Widget>[
            ...?actions,
            rightBack,
          ];
        }
      } else if (automaticallyImplyLeading && !hasDrawer && impliesDismissal) {
        effectiveAutomaticallyImplyLeading = false;
        effectiveActions = <Widget>[
          ...?actions,
          buildAppleBackButton(),
        ];
      }
    } else if (AppleNativeShellService.useNativeControls &&
        leading == null &&
        automaticallyImplyLeading &&
        !hasDrawer &&
        impliesDismissal) {
      effectiveAutomaticallyImplyLeading = false;
      effectiveLeading = buildAppleBackButton();
    }

    return AppBar(
      leading: effectiveLeading,
      automaticallyImplyLeading: effectiveAutomaticallyImplyLeading,
      title: title,
      actions: effectiveActions,
      flexibleSpace: flexibleSpace,
      bottom: bottom,
      elevation: elevation,
      scrolledUnderElevation: scrolledUnderElevation,
      notificationPredicate: notificationPredicate,
      shadowColor: shadowColor,
      surfaceTintColor: surfaceTintColor,
      shape: shape,
      backgroundColor: backgroundColor,
      foregroundColor: foregroundColor,
      iconTheme: iconTheme,
      actionsIconTheme: actionsIconTheme,
      primary: primary,
      centerTitle: centerTitle,
      excludeHeaderSemantics: excludeHeaderSemantics,
      titleSpacing: titleSpacing,
      toolbarOpacity: toolbarOpacity,
      bottomOpacity: bottomOpacity,
      toolbarHeight: toolbarHeight,
      leadingWidth: effectiveLeadingWidth,
      toolbarTextStyle: toolbarTextStyle,
      titleTextStyle: titleTextStyle,
      systemOverlayStyle: systemOverlayStyle,
      forceMaterialTransparency: forceMaterialTransparency,
      clipBehavior: clipBehavior,
      useDefaultSemanticsOrder: useDefaultSemanticsOrder,
    );
  }
}
