import 'package:flutter/rendering.dart';
import 'package:animate_do/animate_do.dart';
import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/widget/eh_codex_style_dropdown.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/extension/widget_extension.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_mixin.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_wheel_speed_controller.dart';
import 'package:throttling/throttling.dart';

import '../config/ui_config.dart';
import '../consts/locale_consts.dart';
import '../database/database.dart';
import '../model/eh_raw_tag.dart';
import '../network/eh_request.dart';
import '../utils/eh_spider_parser.dart';
import '../service/log.dart';
import 'eh_gallery_category_tag.dart';

enum EHSearchConfigDialogType { update, add, filter }

class EHSearchConfigDialog extends StatefulWidget {
  final EHSearchConfigDialogType type;
  final String? quickSearchName;
  final SearchConfig? searchConfig;

  const EHSearchConfigDialog(
      {Key? key, required this.type, this.quickSearchName, this.searchConfig})
      : super(key: key);

  @override
  _EHSearchConfigDialogState createState() => _EHSearchConfigDialogState();
}

class _EHSearchConfigDialogState extends State<EHSearchConfigDialog> {
  String? quickSearchName;
  late SearchConfig searchConfig;

  final ScrollController _bodyScrollController = ScrollController();
  final ScrollController _suggestionScrollController = ScrollController();

  List<TagAutoCompletionMatch> suggestions = [];
  Debouncing debouncing =
      Debouncing(duration: const Duration(milliseconds: 300));

  LayerLink layerLink = LayerLink();
  OverlayEntry? overlayEntry;
  final FocusNode _keywordFocus = FocusNode();
  late final TextEditingController _nameController;
  late final TextEditingController _keywordController;
  late final TextEditingController _minPageController;
  late final TextEditingController _maxPageController;
  DateTime? _firstBackspace;
  bool _excludeNewTags = false;

  @override
  void initState() {
    super.initState();

    if (widget.searchConfig == null) {
      searchConfig = SearchConfig();
    } else {
      searchConfig = widget.searchConfig!.copyWith();
    }

    quickSearchName = widget.quickSearchName;
    _nameController = TextEditingController(text: quickSearchName);
    _keywordController = TextEditingController(text: searchConfig.keyword);
    _minPageController = TextEditingController(
      text: searchConfig.pageAtLeast?.toString(),
    );
    _maxPageController = TextEditingController(
      text: searchConfig.pageAtMost?.toString(),
    );
    _keywordFocus.addListener(() => _firstBackspace = null);
  }

  @override
  void dispose() {
    debouncing.dispose();
    _bodyScrollController.dispose();
    _suggestionScrollController.dispose();
    hideSuggestions();
    _keywordFocus.dispose();
    _nameController.dispose();
    _keywordController.dispose();
    _minPageController.dispose();
    _maxPageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      child: Container(
        height: searchConfig.searchType == SearchType.favorite ? 400 : 500,
        width: 200,
        padding:
            const EdgeInsets.only(top: 24, bottom: 24, left: 12, right: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            buildHeader(),
            Expanded(child: buildBody()),
          ],
        ),
      ),
    ).enableMouseDrag(withScrollBar: false);
  }

  Widget buildHeader() {
    String title = () {
      switch (widget.type) {
        case EHSearchConfigDialogType.update:
          return 'updateQuickSearch'.tr;
        case EHSearchConfigDialogType.add:
          return 'addQuickSearch'.tr;
        case EHSearchConfigDialogType.filter:
          return 'filter'.tr;
      }
    }();

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        if (widget.type == EHSearchConfigDialogType.update)
          EHAppleIconButton(
              icon: const Icon(Icons.delete), onPressed: _handleDeleteConfig),
        if (widget.type == EHSearchConfigDialogType.filter)
          EHAppleIconButton(
              icon: const Icon(Icons.refresh), onPressed: _resetAllConfig),
        if (widget.type == EHSearchConfigDialogType.add)
          EHAppleIconButton(
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(context, rootNavigator: true).pop(),
          ),
        Text(title,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        EHAppleIconButton(icon: const Icon(Icons.check), onPressed: checkAndBack),
      ],
    );
  }

  Widget buildBody() {
    return EHWheelSpeedController(
      controller: _bodyScrollController,
      child: ListView(
        controller: _bodyScrollController,
        scrollCacheExtent: ScrollCacheExtent.pixels(3000),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        children: [
          if (widget.type != EHSearchConfigDialogType.filter)
            _buildSearchConfigName(),
          if (widget.type == EHSearchConfigDialogType.add)
            _buildSearchTypeSelector().marginOnly(top: 16),
          if (searchConfig.searchType == SearchType.favorite)
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildFavoriteTags().marginOnly(top: 20),
                _buildKeywordTextField().marginOnly(top: 20),
                _buildFavoriteHint().marginOnly(top: 8),
              ],
            )
          else
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildCategoryTags().marginOnly(top: 20),
                _buildKeywordTextField().marginOnly(top: 12),
                _buildLanguageSelector().marginOnly(top: 20),
                _buildSearchExpungedGalleriesSwitch(),
                _buildOnlySearchGalleriesWithTorrentsSwitch(),
                _buildPageRangeSelector(),
                _buildRatingSelector(),
                _buildDisableFilterForLanguageSwitch(),
                _buildDisableFilterForUploaderSwitch(),
                _buildDisableFilterForTagsSwitch(),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildSearchConfigName() {
    return EHAppleTextField(
      decoration: InputDecoration(
        isDense: true,
        alignLabelWithHint: true,
        labelText: 'quickSearchName'.tr,
        labelStyle: const TextStyle(fontSize: 12),
      ),
      controller: _nameController,
      onChanged: (title) => quickSearchName = title,
    );
  }

  Widget _buildSearchTypeSelector() {
    const List<SearchType> options = [
      SearchType.gallery,
      SearchType.favorite,
      SearchType.watched,
    ];
    return Center(
      child: ThemeConfig.isApple
          ? GlassSegmentedControl(
              selectedIndex: options.indexOf(searchConfig.searchType),
              segments: [
                for (final type in options)
                  GlassSegment(label: type.name.tr),
              ],
              onSegmentSelected: (index) =>
                  setState(() => searchConfig.searchType = options[index]),
            )
          : CupertinoSlidingSegmentedControl<SearchType>(
              groupValue: searchConfig.searchType,
              children: {
                SearchType.gallery: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 44),
                    child: Center(child: Text('gallery'.tr))),
                SearchType.favorite: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 44),
                    child: Center(child: Text('favorite'.tr))),
                SearchType.watched: ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 44),
                    child: Center(child: Text('watched'.tr))),
              },
              onValueChanged: (type) =>
                  setState(() => searchConfig.searchType = type!),
            ),
    );
  }

  Widget _buildFavoriteTags() {
    return Column(
      children: [0, 2, 4, 6, 8]
          .map((tagIndex) => Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  _buildTag(
                    category: favoriteSetting.favoriteTagNames[tagIndex],
                    enabled: (searchConfig.searchFavoriteCategoryIndex ??
                            tagIndex) ==
                        tagIndex,
                    color: UIConfig.favoriteTagColor[tagIndex],
                    onTap: () => setState(() {
                      if (searchConfig.searchFavoriteCategoryIndex ==
                          tagIndex) {
                        searchConfig.searchFavoriteCategoryIndex = null;
                      } else {
                        searchConfig.searchFavoriteCategoryIndex = tagIndex;
                      }
                    }),
                  ),
                  _buildTag(
                    category: favoriteSetting.favoriteTagNames[tagIndex + 1],
                    enabled: (searchConfig.searchFavoriteCategoryIndex ??
                            tagIndex + 1) ==
                        tagIndex + 1,
                    color: UIConfig.favoriteTagColor[tagIndex + 1],
                    onTap: () {
                      setState(() {
                        if (searchConfig.searchFavoriteCategoryIndex ==
                            tagIndex + 1) {
                          searchConfig.searchFavoriteCategoryIndex = null;
                        } else {
                          searchConfig.searchFavoriteCategoryIndex =
                              tagIndex + 1;
                        }
                      });
                    },
                  ),
                ],
              ).marginOnly(top: tagIndex == 0 ? 0 : 4))
          .toList(),
    );
  }

  Widget _buildKeywordTextField() {
    final tags = searchConfig.tags ?? const <TagData>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (tags.isNotEmpty)
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final tag in tags)
                InputChip(
                  label: Text(
                    SearchConfig.formatTag(tag, withTranslation: true),
                  ),
                  onDeleted:
                      () => setState(() {
                        _firstBackspace = null;
                        tags.remove(tag);
                      }),
                  deleteButtonTooltipMessage: 'delete'.tr,
                  onPressed: () => _editTagPolarity(tag),
                ),
            ],
          ),
        Row(
          children: [
            Expanded(
              child: CompositedTransformTarget(
                link: layerLink,
                child: Focus(
                  canRequestFocus: false,
                  onKeyEvent: (_, event) => _handleDeleteTag(event),
                  child: EHAppleTextField(
                    focusNode: _keywordFocus,
                    decoration: InputDecoration(
                      isDense: true,
                      alignLabelWithHint: true,
                      labelText: 'keyword'.tr,
                      labelStyle: const TextStyle(fontSize: 12),
                      hintText:
                          tags.isEmpty || !GetPlatform.isDesktop
                              ? null
                              : 'backspace2DeleteTag'.tr,
                    ),
                    controller: _keywordController,
                    onTap: hideSuggestions,
                    onChanged: (keyword) {
                      _firstBackspace = null;
                      searchConfig.keyword = keyword;
                      waitAndSearchTags(keyword);
                    },
                    onSubmitted: (keyword) {
                      if (keyword.trim().isNotEmpty) {
                        addSearchTag(
                          TagData(namespace: '', key: keyword.trim()),
                        );
                      }
                      _keywordFocus.requestFocus();
                    },
                  ),
                ),
              ),
            ),
            EHAppleIconButton(
              icon: Icon(
                _excludeNewTags
                    ? Icons.remove_circle
                    : Icons.remove_circle_outline,
              ),
              tooltip: 'excludeSearchTag'.tr,
              onPressed:
                  () => setState(() => _excludeNewTags = !_excludeNewTags),
            ),
          ],
        ),
      ],
    );
  }

  void _editTagPolarity(TagData tag) {
    final tags = searchConfig.tags!;
    final next = SearchConfig.withExcludedTag(
      tag,
      !SearchConfig.isExcludedTag(tag),
    );
    setState(() {
      if (tags.any(
        (other) => other.namespace == next.namespace && other.key == next.key,
      )) {
        tags.remove(tag);
      } else {
        tags[tags.indexOf(tag)] = next;
      }
    });
  }

  Widget _buildFavoriteHint() {
    return Text(
      'favoriteHint'.tr,
      style: TextStyle(
        fontSize: 12,
        height: 1.6,
        color: UIConfig.searchConfigDialogHintTextColor,
      ),
    );
  }

  OverlayEntry _buildSuggestions(String keyword) {
    return OverlayEntry(
      builder: (overlayContext) => Positioned.fill(
        child: Align(
          alignment: Alignment.topLeft,
          child: CompositedTransformFollower(
            link: layerLink,
            showWhenUnlinked: false,
            targetAnchor: Alignment.bottomLeft,
            followerAnchor: Alignment.topLeft,
            child: Material(
              child: Container(
                constraints: const BoxConstraints(maxWidth: 236, maxHeight: 150),
                decoration: BoxDecoration(
                  boxShadow: [
                    BoxShadow(
                      color: UIConfig.searchConfigDialogSuggestionShadowColor(overlayContext),
                      blurRadius: 4,
                      blurStyle: BlurStyle.outer,
                    ),
                  ],
                ),
                child: SearchSuggestionList(
                  currentKeyword: keyword,
                  suggestions: suggestions,
                  scrollController: _suggestionScrollController,
                  onTapSuggestion: (match) => addSearchTag(
                    match.tagData,
                    exclude: _excludeNewTags || match.operator == '-',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCategoryTags() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _buildTag(
              category: 'Doujinshi',
              enabled: searchConfig.includeDoujinshi,
              onTap: () => setState(() => searchConfig.includeDoujinshi =
                  !searchConfig.includeDoujinshi),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeDoujinshi = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeDoujinshi = true;
                });
              },
            ),
            _buildTag(
              category: 'Manga',
              enabled: searchConfig.includeManga,
              onTap: () => setState(
                  () => searchConfig.includeManga = !searchConfig.includeManga),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeManga = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeManga = true;
                });
              },
            ),
          ],
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _buildTag(
              category: 'Image Set',
              enabled: searchConfig.includeImageSet,
              onTap: () => setState(() =>
                  searchConfig.includeImageSet = !searchConfig.includeImageSet),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeImageSet = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeImageSet = true;
                });
              },
            ),
            _buildTag(
              category: 'Game CG',
              enabled: searchConfig.includeGameCg,
              onTap: () => setState(() =>
                  searchConfig.includeGameCg = !searchConfig.includeGameCg),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeGameCg = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeGameCg = true;
                });
              },
            ),
          ],
        ).marginOnly(top: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _buildTag(
              category: 'Artist CG',
              enabled: searchConfig.includeArtistCG,
              onTap: () => setState(() =>
                  searchConfig.includeArtistCG = !searchConfig.includeArtistCG),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeArtistCG = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeArtistCG = true;
                });
              },
            ),
            _buildTag(
              category: 'Cosplay',
              enabled: searchConfig.includeCosplay,
              onTap: () => setState(() =>
                  searchConfig.includeCosplay = !searchConfig.includeCosplay),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeCosplay = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeCosplay = true;
                });
              },
            ),
          ],
        ).marginOnly(top: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _buildTag(
              category: 'Non-H',
              enabled: searchConfig.includeNonH,
              onTap: () => setState(
                  () => searchConfig.includeNonH = !searchConfig.includeNonH),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeNonH = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeNonH = true;
                });
              },
            ),
            _buildTag(
              category: 'Asian Porn',
              enabled: searchConfig.includeAsianPorn,
              onTap: () => setState(() => searchConfig.includeAsianPorn =
                  !searchConfig.includeAsianPorn),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeAsianPorn = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeAsianPorn = true;
                });
              },
            ),
          ],
        ).marginOnly(top: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _buildTag(
              category: 'Western',
              enabled: searchConfig.includeWestern,
              onTap: () => setState(() =>
                  searchConfig.includeWestern = !searchConfig.includeWestern),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeWestern = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeWestern = true;
                });
              },
            ),
            _buildTag(
              category: 'Misc',
              enabled: searchConfig.includeMisc,
              onTap: () => setState(
                  () => searchConfig.includeMisc = !searchConfig.includeMisc),
              onLongPress: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeMisc = true;
                });
              },
              onSecondaryTap: () {
                setState(() {
                  searchConfig.disableAllCategories();
                  searchConfig.includeMisc = true;
                });
              },
            ),
          ],
        ).marginOnly(top: 4),
      ],
    );
  }

  Widget _buildLanguageSelector() {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('language'.tr, style: const TextStyle(fontSize: 15)),
      trailing: EHCodexStyleDropdown<String?>(
        value: searchConfig.language,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: (String? newValue) =>
            setState(() => searchConfig.language = newValue),
        menuMaxHeight: 200,
        items: [
          DropdownMenuItem(child: Text('nope'.tr), value: null),
          ...LocaleConsts.language2Abbreviation.keys
              .where((language) => language != 'japanese')
              .map((language) => DropdownMenuItem(
                  child: Text(language.capitalizeFirst!), value: language))
              .toList(),
        ],
      ),
    );
  }

  Widget _buildSearchExpungedGalleriesSwitch() {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('onlySearchExpungedGalleries'.tr,
          style: const TextStyle(fontSize: 15)),
      trailing: EHAppleSwitch(
        value: searchConfig.onlySearchExpungedGalleries,
        onChanged: (bool value) =>
            setState(() => searchConfig.onlySearchExpungedGalleries = value),
      ),
    );
  }

  Widget _buildOnlySearchGalleriesWithTorrentsSwitch() {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('onlyShowGalleriesWithTorrents'.tr,
          style: const TextStyle(fontSize: 15)),
      trailing: EHAppleSwitch(
        value: searchConfig.onlyShowGalleriesWithTorrents,
        onChanged: (bool value) =>
            setState(() => searchConfig.onlyShowGalleriesWithTorrents = value),
      ),
    );
  }

  Widget _buildPageRangeSelector() {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: Text('pagesBetween'.tr, style: const TextStyle(fontSize: 15))),
          GestureDetector(
            child: const Icon(Icons.help, size: 15).marginOnly(left: 4),
            onTap: () => toast('pageRangeSelectHint'.tr, isShort: false),
          ),
        ],
      ),
      trailing: SizedBox(
        width: 110,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            SizedBox(
              width: 40,
              child: CupertinoTextField(
                controller: _minPageController,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'\d'))
                ],
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: Theme.of(context).textTheme.bodyLarge?.color),
                onChanged: (value) => searchConfig.pageAtLeast =
                    value.isEmpty ? null : int.parse(value),
              ),
            ),
            Text('to'.tr),
            SizedBox(
              width: 40,
              child: CupertinoTextField(
                controller: _maxPageController,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'\d'))
                ],
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: Theme.of(context).textTheme.bodyLarge?.color),
                onChanged: (value) => searchConfig.pageAtMost =
                    value.isEmpty ? null : int.parse(value),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRatingSelector() {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('minimumRating'.tr, style: const TextStyle(fontSize: 15)),
      trailing: SizedBox(
        width: 50,
        child: EHCodexStyleDropdown<int>(
          value: searchConfig.minimumRating,
          elevation: 4,
          onChanged: (int? newValue) {
            setState(() {
              searchConfig.minimumRating = newValue!;
            });
          },
          items: const [
            DropdownMenuItem(child: Text('1'), value: 1),
            DropdownMenuItem(child: Text('2'), value: 2),
            DropdownMenuItem(child: Text('3'), value: 3),
            DropdownMenuItem(child: Text('4'), value: 4),
            DropdownMenuItem(child: Text('5'), value: 5),
          ],
        ),
      ),
    );
  }

  Widget _buildDisableFilterForLanguageSwitch() {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('disableFilterForLanguage'.tr,
          style: const TextStyle(fontSize: 15)),
      trailing: EHAppleSwitch(
        value: searchConfig.disableFilterForLanguage,
        onChanged: (bool value) =>
            setState(() => searchConfig.disableFilterForLanguage = value),
      ),
    );
  }

  Widget _buildDisableFilterForUploaderSwitch() {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title: Text('disableFilterForUploader'.tr,
          style: const TextStyle(fontSize: 15)),
      trailing: EHAppleSwitch(
        value: searchConfig.disableFilterForUploader,
        onChanged: (bool value) =>
            setState(() => searchConfig.disableFilterForUploader = value),
      ),
    );
  }

  Widget _buildDisableFilterForTagsSwitch() {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      title:
          Text('disableFilterForTags'.tr, style: const TextStyle(fontSize: 15)),
      trailing: EHAppleSwitch(
        value: searchConfig.disableFilterForTags,
        onChanged: (bool value) =>
            setState(() => searchConfig.disableFilterForTags = value),
      ),
    );
  }

  Widget _buildTag({
    required String category,
    required bool enabled,
    Color? color,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
    VoidCallback? onSecondaryTap,
  }) {
    return EHGalleryCategoryTag(
      category: category,
      width: 115,
      height: 30,
      enabled: enabled,
      color: color,
      textStyle: const TextStyle(
          height: 1, fontSize: 16, color: UIConfig.galleryCategoryTagTextColor),
      onTap: onTap,
      onLongPress: onLongPress,
      onSecondaryTap: onSecondaryTap,
    );
  }

  void _resetAllConfig() {
    setState(() {
      searchConfig = SearchConfig(searchType: searchConfig.searchType);
      suggestions.clear();
      _keywordController.clear();
      _minPageController.clear();
      _maxPageController.clear();
      _firstBackspace = null;
      _excludeNewTags = false;
      hideSuggestions();
    });
  }

  Future<void> _handleDeleteConfig() async {
    bool? result = await Get.dialog(EHDialog(title: 'delete'.tr + '?'));

    if (result == true) {
      quickSearchService.removeQuickSearch(quickSearchName!);
      Navigator.of(context, rootNavigator: true).pop();
    }
  }

  KeyEventResult _handleDeleteTag(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.backspace ||
        !_keywordFocus.hasFocus ||
        _keywordController.text.isNotEmpty ||
        (searchConfig.tags?.isEmpty ?? true)) {
      _firstBackspace = null;
      return KeyEventResult.ignored;
    }
    final now = DateTime.now();
    final first = _firstBackspace;
    if (first != null &&
        now.difference(first) < const Duration(milliseconds: 650)) {
      _firstBackspace = null;
      setState(() => searchConfig.tags!.removeLast());
    } else {
      _firstBackspace = now;
    }
    return KeyEventResult.handled;
  }

  /// search only if there's no timer active (300ms)
  Future<void> waitAndSearchTags(String keyword) async {
    hideSuggestions();
    if (keyword.isEmpty) {
      return;
    }

    /// only search after 300ms
    debouncing.debounce(() => searchTags(keyword));
  }

  Future<void> searchTags(String keyword) async {
    if (!mounted || _keywordController.text != keyword) return;
    List<TagAutoCompletionMatch> matches;
    log.info('search for ${searchConfig.keyword}');

    /// chinese => database; other => EH api
    if (tagTranslationService.isReady) {
      matches = await tagTranslationService.searchTags(keyword, limit: 100);
    } else {
      try {
        String lastPart = keyword.split(' ').last;
        String effectivePart = lastPart;
        String? operator;
        if (lastPart.startsWith('-') || lastPart.startsWith('~')) {
          operator = lastPart[0];
          effectivePart = lastPart.substring(1);
        }

        if (effectivePart.isEmpty) {
          matches = [];
        } else {
          List<EHRawTag> tags = await ehRequest.requestTagSuggestion(
            effectivePart,
            EHSpiderParser.tagSuggestion2TagList,
          );
          matches =
              tags
                  .map(
                    (t) => (
                      searchText: keyword,
                      matchStart: keyword.length - lastPart.length,
                      matchEnd: keyword.length,
                      tagData: TagData(namespace: t.namespace, key: t.key),
                      operator: operator,
                      score: 0.0,
                      namespaceMatch:
                          t.namespace.contains(effectivePart)
                              ? (
                                start: t.namespace.indexOf(effectivePart),
                                end:
                                    t.namespace.indexOf(effectivePart) +
                                    effectivePart.length,
                              )
                              : null,
                      translatedNamespaceMatch: null,
                      keyMatch:
                          t.key.contains(effectivePart)
                              ? (
                                start: t.key.indexOf(effectivePart),
                                end:
                                    t.key.indexOf(effectivePart) +
                                    effectivePart.length,
                              )
                              : null,
                      tagNameMatch: null,
                    ),
                  )
                  .toList();
        }
      } on DioException catch (e) {
        log.error('Request tag suggestion failed', e);
        matches = [];
      }
    }

    if (!mounted || _keywordController.text != keyword) return;
    suggestions = matches;
    if (matches.isNotEmpty) showSuggestions(keyword);
  }

  void showSuggestions(String keyword) {
    hideSuggestions();
    overlayEntry = _buildSuggestions(keyword);
    Overlay.of(context).insert(overlayEntry!);
  }

  void hideSuggestions() {
    overlayEntry?.remove();
    overlayEntry?.dispose();
    overlayEntry = null;
  }

  void addSearchTag(TagData tag, {bool? exclude}) {
    if (exclude ?? _excludeNewTags) {
      tag = SearchConfig.withExcludedTag(tag, true);
    }
    hideSuggestions();
    _keywordController.clear();
    searchConfig.keyword = '';
    _firstBackspace = null;
    final tags = searchConfig.tags ??= [];
    if (!tags.any(
      (existing) =>
          existing.namespace == tag.namespace && existing.key == tag.key,
    )) {
      setState(() => tags.add(tag));
    }
  }

  void checkAndBack() {
    final Map<String, dynamic> result = {
      'searchConfig': searchConfig,
      'quickSearchName': quickSearchName,
    };

    if (widget.type == EHSearchConfigDialogType.filter) {
      Navigator.of(context, rootNavigator: true).pop(result);
      return;
    }

    if (quickSearchName?.isEmpty ?? true) {
      toast('pleaseInputValidName'.tr);
      return;
    }

    Navigator.of(context, rootNavigator: true).pop(result);
  }
}

class SearchSuggestionList extends StatelessWidget {
  final String currentKeyword;
  final List<TagAutoCompletionMatch> suggestions;
  final ValueChanged<TagAutoCompletionMatch> onTapSuggestion;
  final ScrollController scrollController;

  const SearchSuggestionList({
    Key? key,
    required this.currentKeyword,
    required this.suggestions,
    required this.onTapSuggestion,
    required this.scrollController,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return EHWheelSpeedController(
      controller: scrollController,
      child: ListView.builder(
        itemCount: suggestions.length,
        padding: EdgeInsets.zero,
        shrinkWrap: true,
        controller: scrollController,
        itemBuilder: (_, index) {
          return FadeIn(
            duration: const Duration(milliseconds: 400),
            child: ListTile(
              dense: true,
              visualDensity: const VisualDensity(vertical: -4),
              minVerticalPadding: 0,
              title: highlightRawTag(
                context,
                suggestions[index],
                TextStyle(
                    fontSize: UIConfig.searchDialogSuggestionTitleTextSize,
                    color: UIConfig.searchPageSuggestionTitleColor(context)),
                const TextStyle(
                    fontSize: UIConfig.searchDialogSuggestionTitleTextSize,
                    color: UIConfig.searchPageSuggestionHighlightColor),
                singleLine: true,
              ),
              subtitle: suggestions[index].tagData.tagName == null
                  ? null
                  : highlightTranslatedTag(
                      context,
                      suggestions[index],
                      TextStyle(
                          fontSize:
                              UIConfig.searchDialogSuggestionSubTitleTextSize,
                          color: UIConfig.searchPageSuggestionSubTitleColor(
                              context)),
                      const TextStyle(
                          fontSize:
                              UIConfig.searchDialogSuggestionSubTitleTextSize,
                          color: UIConfig.searchPageSuggestionHighlightColor,
                        ),
                        singleLine: true,
                      ),
              onTap: () => onTapSuggestion(suggestions[index]),
            ),
          );
        },
      ),
    );
  }
}
