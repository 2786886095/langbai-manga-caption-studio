import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'app_localization.dart';
import 'app_theme.dart';
import 'models.dart';

/// Builds a toolbar button label with explicit bundled font family and
/// fallback chain. Flutter's stock `DesktopTextSelectionToolbarButton.text`
/// and Cupertino toolbar buttons use `TextStyle(inherit: false)` with no
/// `fontFamily`, which drops `ThemeData.fontFamily` on offline CanvasKit Web
/// and renders CJK labels (`剪切`/`复制`/`粘贴`/`全选`) as tofu boxes `[?]`.
Widget _toolbarLabel(
  BuildContext context,
  String label, {
  required bool enabled,
  double fontSize = 14.0,
  Color? overrideColor,
  bool inheritTextColor = false,
}) {
  final scheme = Theme.of(context).colorScheme;
  final baseColor = overrideColor ??
      (inheritTextColor
          ? DefaultTextStyle.of(context).style.color ??
              (scheme.brightness == Brightness.dark
                  ? Colors.white
                  : Colors.black87)
          : (scheme.brightness == Brightness.dark
              ? Colors.white
              : Colors.black87));
  final effectiveColor = enabled ? baseColor : baseColor.withValues(alpha: 0.38);
  return Text(
    label,
    overflow: TextOverflow.ellipsis,
    style: normalizeAppFontStyle(TextStyle(
      fontFamily: defaultBubbleFontFamily,
      fontFamilyFallback: appUiFontFamilyFallback,
      fontSize: fontSize,
      letterSpacing: -0.15,
      fontWeight: FontWeight.w500,
      color: effectiveColor,
    )),
  );
}

List<Widget> _buildAdaptiveFontSafeButtons(
  BuildContext context,
  List<ContextMenuButtonItem> buttonItems,
) {
  final platform = Theme.of(context).platform;
  switch (platform) {
    case TargetPlatform.iOS:
      return [
        for (final item in buttonItems)
          CupertinoTextSelectionToolbarButton(
            onPressed: item.onPressed,
            child: _toolbarLabel(
              context,
              AdaptiveTextSelectionToolbar.getButtonLabel(context, item),
              enabled: item.onPressed != null,
              fontSize: 15.0,
            ),
          ),
      ];
    case TargetPlatform.macOS:
      return [
        for (final item in buttonItems)
          CupertinoDesktopTextSelectionToolbarButton(
            onPressed: item.onPressed,
            child: Builder(
              builder: (btnCtx) => _toolbarLabel(
                btnCtx,
                AdaptiveTextSelectionToolbar.getButtonLabel(btnCtx, item),
                enabled: item.onPressed != null,
                fontSize: 14.0,
                inheritTextColor: true,
              ),
            ),
          ),
      ];
    case TargetPlatform.android:
      return [
        for (var i = 0; i < buttonItems.length; i++)
          TextSelectionToolbarTextButton(
            padding:
                TextSelectionToolbarTextButton.getPadding(i, buttonItems.length),
            onPressed: buttonItems[i].onPressed,
            alignment: AlignmentDirectional.centerStart,
            child: _toolbarLabel(
              context,
              AdaptiveTextSelectionToolbar.getButtonLabel(
                context,
                buttonItems[i],
              ),
              enabled: buttonItems[i].onPressed != null,
              fontSize: 14.0,
            ),
          ),
      ];
    case TargetPlatform.fuchsia:
    case TargetPlatform.linux:
    case TargetPlatform.windows:
      return [
        for (final item in buttonItems)
          DesktopTextSelectionToolbarButton(
            onPressed: item.onPressed,
            child: _toolbarLabel(
              context,
              AdaptiveTextSelectionToolbar.getButtonLabel(context, item),
              enabled: item.onPressed != null,
              fontSize: 14.0,
            ),
          ),
      ];
  }
}

/// A predictable Chinese text menu for desktop right-click and mobile long-press.
Widget buildAppTextContextMenu(
  BuildContext context,
  EditableTextState editableTextState,
) {
  final value = editableTextState.textEditingValue;
  final selection = value.selection;
  final hasSelection = selection.isValid && !selection.isCollapsed;
  final isReadOnly = editableTextState.widget.readOnly;
  final isAllSelected = value.text.isNotEmpty &&
      selection.isValid &&
      selection.start == 0 &&
      selection.end == value.text.length;

  void closeThen(VoidCallback action) {
    ContextMenuController.removeAny();
    action();
  }

  final items = <ContextMenuButtonItem>[
    if (!isReadOnly)
      ContextMenuButtonItem(
        type: ContextMenuButtonType.cut,
        label: tr('剪切'),
        onPressed: hasSelection
            ? () => closeThen(
                  () => editableTextState.cutSelection(
                    SelectionChangedCause.toolbar,
                  ),
                )
            : null,
      ),
    ContextMenuButtonItem(
      type: ContextMenuButtonType.copy,
      label: tr('复制'),
      onPressed: hasSelection
          ? () => closeThen(
                () => editableTextState.copySelection(
                  SelectionChangedCause.toolbar,
                ),
              )
          : null,
    ),
    if (!isReadOnly)
      ContextMenuButtonItem(
        type: ContextMenuButtonType.paste,
        label: tr('粘贴'),
        onPressed: () => closeThen(
          () => editableTextState.pasteText(
            SelectionChangedCause.toolbar,
          ),
        ),
      ),
    ContextMenuButtonItem(
      type: ContextMenuButtonType.selectAll,
      label: tr('全选'),
      onPressed: value.text.isNotEmpty && !isAllSelected
          ? () => closeThen(
                () => editableTextState.selectAll(
                  SelectionChangedCause.toolbar,
                ),
              )
          : null,
    ),
  ];

  return AdaptiveTextSelectionToolbar(
    anchors: editableTextState.contextMenuAnchors,
    children: _buildAdaptiveFontSafeButtons(context, items),
  );
}
