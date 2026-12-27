import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart';

import '../../network/network_route.dart';

/// Lifecycle / availability status of an account slot in the pool.
enum AccountPoolStatus {
  /// Enabled, bound to a distinct route, and ready to serve requests.
  active,

  /// Manually disabled by the user (route released).
  disabled,

  /// Temporarily paused due to 509 image limit or 429 rate limit.
  cooldown,

  /// IP or account ban detected on this slot's bound route.
  banned,

  /// Cookies expired / logged out / Sad Panda on EX; requires re-login.
  authExpired,

  /// Enabled, but no distinct-IP route is currently available to bind 1-to-1.
  noRoute,
}

/// Reason a slot failed during a request.
enum AccountFailureKind {
  limit509,
  rateLimit429,
  banned,
  authExpired,

  /// An empty answer, which need not say anything about the login.
  blankPage,
}

/// Typed exception thrown by [AccountPoolService] operations.
class AccountPoolException implements Exception {
  const AccountPoolException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'AccountPoolException($code): $message';
}

/// Per-request cookie isolation hook attached to `RequestOptions.extra`.
///
/// When present on a request for a non-primary slot, [EHCookieManager] injects
/// ONLY this slot's cookies and routes any `Set-Cookie` responses back ONLY to
/// [onSetCookies], never touching the primary `EHCookieManager` or `UserSetting`.
class AccountCookieContext {
  const AccountCookieContext({
    required this.accountId,
    required this.slotNumber,
    required this.isPrimary,
    required this.readCookies,
    required this.onSetCookies,
  });

  final String accountId;
  final int slotNumber;
  final bool isPrimary;
  final List<Cookie> Function() readCookies;
  final Future<void> Function(List<Cookie> cookies) onSetCookies;
}

/// An active candidate route eligible for 1-to-1 IP binding to an account slot.
@immutable
class AccountRouteCandidate {
  const AccountRouteCandidate({
    required this.route,
    this.nodeName,
    this.exitIp,
    this.isProxyLane = false,
  });

  final NetworkRoute route;
  final String? nodeName;
  final String? exitIp;
  final bool isProxyLane;

  String get routeId => route.id;
}

/// Encrypted-vault-only credentials for a pool worker account.
///
/// NEVER persisted to SQLite, NEVER synced over LAN, and NEVER logged.
@immutable
class AccountPoolCredentials {
  const AccountPoolCredentials({
    required this.ipbMemberId,
    required this.ipbPassHash,
    this.igneous,
    this.sk,
    this.extraCookies = const <String, String>{},
  });

  final int ipbMemberId;
  final String ipbPassHash;
  final String? igneous;
  final String? sk;
  final Map<String, String> extraCookies;

  bool get hasIgneous =>
      igneous != null && igneous!.isNotEmpty && igneous != 'mystery';

  /// Builds the full cookie list for an outgoing EH/EX request.
  List<Cookie> toRequestCookies() {
    final Map<String, String> merged = <String, String>{
      'nw': '1',
      'datatags': '1',
      ...extraCookies,
      'ipb_member_id': ipbMemberId.toString(),
      'ipb_pass_hash': ipbPassHash,
      if (hasIgneous) 'igneous': igneous!,
      if (sk != null && sk!.isNotEmpty) 'sk': sk!,
    };
    return <Cookie>[
      for (final MapEntry<String, String> e in merged.entries)
        Cookie(e.key, e.value),
    ];
  }

  /// Merges `Set-Cookie` headers returned on this slot's own responses.
  AccountPoolCredentials mergeSetCookies(List<Cookie> incoming) {
    String nextPassHash = ipbPassHash;
    String? nextIgneous = igneous;
    String? nextSk = sk;
    final Map<String, String> nextExtra = Map<String, String>.from(
      extraCookies,
    );

    // An answer to a dropped session signs out. Only a new login may replace
    // the saved one, and never by that of another account.
    bool isEmptied(String value) =>
        value.isEmpty || value == '0' || value == 'deleted';
    final bool isOtherAccount = incoming.any(
      (Cookie c) =>
          c.name == 'ipb_member_id' && c.value != ipbMemberId.toString(),
    );

    for (final Cookie c in incoming) {
      if (c.name == '__utmp') {
        continue;
      }
      if (c.name == 'igneous' && c.value == 'mystery') {
        continue;
      }
      if (c.name == 'nw' || c.name == 'datatags') {
        continue;
      }
      switch (c.name) {
        case 'ipb_member_id':
          break;
        case 'ipb_pass_hash':
          if (!isOtherAccount && !isEmptied(c.value)) {
            nextPassHash = c.value;
          }
        case 'igneous':
          if (!isOtherAccount && !isEmptied(c.value)) {
            nextIgneous = c.value;
          }
        case 'sk':
          if (!isOtherAccount && !isEmptied(c.value)) {
            nextSk = c.value;
          }
        default:
          nextExtra[c.name] = c.value;
      }
    }

    return AccountPoolCredentials(
      ipbMemberId: ipbMemberId,
      ipbPassHash: nextPassHash,
      igneous: nextIgneous,
      sk: nextSk,
      extraCookies: Map<String, String>.unmodifiable(nextExtra),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'ipb_member_id': ipbMemberId,
    'ipb_pass_hash': ipbPassHash,
    if (igneous != null) 'igneous': igneous,
    if (sk != null) 'sk': sk,
    if (extraCookies.isNotEmpty) 'extra': extraCookies,
  };

  static AccountPoolCredentials? fromJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final int? memberId = switch (json['ipb_member_id']) {
      final int v => v,
      final String s => int.tryParse(s),
      _ => null,
    };
    final String? passHash = json['ipb_pass_hash']?.toString();
    if (memberId == null ||
        memberId <= 0 ||
        passHash == null ||
        passHash.isEmpty) {
      return null;
    }
    final Map<String, String> extra = <String, String>{};
    final Object? rawExtra = json['extra'];
    if (rawExtra is Map) {
      rawExtra.forEach((Object? k, Object? v) {
        if (k is String && v != null) {
          extra[k] = v.toString();
        }
      });
    }
    return AccountPoolCredentials(
      ipbMemberId: memberId,
      ipbPassHash: passHash,
      igneous: json['igneous']?.toString(),
      sk: json['sk']?.toString(),
      extraCookies: Map<String, String>.unmodifiable(extra),
    );
  }

  static AccountPoolCredentials? fromCookies(List<Cookie> cookies) {
    int? memberId;
    String? passHash;
    String? igneous;
    String? sk;
    final Map<String, String> extra = <String, String>{};

    for (final Cookie c in cookies) {
      final String name = c.name.trim();
      final String value = c.value.trim();
      if (name.isEmpty || value.isEmpty) {
        continue;
      }
      if (name == '__utmp' || name == 'nw' || name == 'datatags') {
        continue;
      }
      switch (name) {
        case 'ipb_member_id':
          memberId = int.tryParse(value);
        case 'ipb_pass_hash':
          passHash = value;
        case 'igneous':
          if (value != 'mystery' && value != 'deleted') {
            igneous = value;
          }
        case 'sk':
          sk = value;
        default:
          extra[name] = value;
      }
    }

    if (memberId == null ||
        memberId <= 0 ||
        passHash == null ||
        passHash.isEmpty ||
        passHash == '0') {
      return null;
    }

    return AccountPoolCredentials(
      ipbMemberId: memberId,
      ipbPassHash: passHash,
      igneous: igneous,
      sk: sk,
      extraCookies: Map<String, String>.unmodifiable(extra),
    );
  }

  @override
  String toString() =>
      'AccountPoolCredentials(memberId=$ipbMemberId, hasIgneous=$hasIgneous, hasSk=${sk != null && sk!.isNotEmpty})';
}

/// Immutable view of a single account slot (primary `#1` or pool worker `#1..#8`).
@immutable
class AccountPoolSlot {
  const AccountPoolSlot({
    required this.slotNumber,
    required this.id,
    required this.isPrimary,
    this.userName,
    this.ipbMemberId,
    this.hasIgneous = false,
    this.enabled = true,
    this.status = AccountPoolStatus.active,
    this.credits,
    this.gp,
    this.imageLimitUsed,
    this.imageLimitMax,
    this.autoExchangeCreditsToGp = false,
    this.lastClaimUtcDay,
    this.lastClaimInfo,
    this.boundRouteId,
    this.boundNodeName,
    this.boundExitIp,
    this.cooldownUntilMs,
  });

  final int slotNumber;
  final String id;
  final bool isPrimary;
  final String? userName;
  final int? ipbMemberId;
  final bool hasIgneous;
  final bool enabled;
  final AccountPoolStatus status;
  final int? credits;
  final int? gp;
  final int? imageLimitUsed;
  final int? imageLimitMax;
  final bool autoExchangeCreditsToGp;
  final String? lastClaimUtcDay;
  final String? lastClaimInfo;
  final String? boundRouteId;
  final String? boundNodeName;
  final String? boundExitIp;
  final int? cooldownUntilMs;

  bool get isUsableNow =>
      enabled && status == AccountPoolStatus.active && boundRouteId != null;

  /// Human-readable label shown on route rows, e.g. `#1 主账号` or `#2 alice`.
  String get displayLabel {
    final String name =
        (userName != null && userName!.trim().isNotEmpty)
            ? userName!.trim()
            : (isPrimary ? '主账号' : 'Account $slotNumber');
    return '#$slotNumber $name';
  }

  Map<String, dynamic> toBridgeJson() => <String, dynamic>{
    'slotNumber': slotNumber,
    'id': id,
    'isPrimary': isPrimary,
    'userName': userName,
    'ipbMemberId': ipbMemberId,
    'hasIgneous': hasIgneous,
    'enabled': enabled,
    'status': status.name,
    'credits': credits,
    'gp': gp,
    'imageLimitUsed': imageLimitUsed,
    'imageLimitMax': imageLimitMax,
    'autoExchangeCreditsToGp': autoExchangeCreditsToGp,
    'lastClaimUtcDay': lastClaimUtcDay,
    'lastClaimInfo': lastClaimInfo,
    'boundRouteId': boundRouteId,
    'boundNodeName': boundNodeName,
    'boundExitIp': boundExitIp,
    'cooldownUntilMs': cooldownUntilMs,
  };
}

/// Parsed snapshot of `https://e-hentai.org/exchange.php?t=gp`.
@immutable
class GpExchangePageInfo {
  const GpExchangePageInfo({
    this.credits,
    this.gp,
    this.lowestAskCreditsPerKgp,
    this.buyFormFields = const <String, String>{},
  });

  final int? credits;
  final int? gp;
  final int? lowestAskCreditsPerKgp;
  final Map<String, String> buyFormFields;
}

/// Result of attempting to exchange an account's Credits into GP.
@immutable
class GpExchangeResult {
  const GpExchangeResult({
    required this.exchanged,
    required this.boughtKgp,
    this.askPricePerKgp,
    this.creditsAfter,
    this.gpAfter,
    this.message,
  });

  final bool exchanged;
  final int boughtKgp;
  final int? askPricePerKgp;
  final int? creditsAfter;
  final int? gpAfter;
  final String? message;
}

/// Active lease returned by `AccountPoolService.acquireSlot`.
class AccountLease {
  const AccountLease({
    required this.accountId,
    required this.slotNumber,
    required this.isPrimary,
    required this.boundRoute,
    this.cookieContext,
  });

  final String accountId;
  final int slotNumber;
  final bool isPrimary;
  final NetworkRoute boundRoute;
  final AccountCookieContext? cookieContext;
}

/// Pure parsing helpers for account pool cookies, UTC days, daily bonus, and
/// Credits/GP balances.
class AccountPoolParsers {
  AccountPoolParsers._();

  /// Returns `YYYY-MM-DD` in UTC (matching `ScheduleService.dawnClaimKey`).
  static String utcDayString(DateTime time) =>
      time.toUtc().toIso8601String().substring(0, 10);

  /// Parses cookie inputs from String (`a=1; b=2`), Map, or List<Map> without
  /// ever logging raw cookie values.
  static List<Cookie> parseCookiesInput(Object? raw) {
    final List<Cookie> result = <Cookie>[];
    if (raw is List<Cookie>) {
      return List<Cookie>.from(raw);
    }
    if (raw is String) {
      for (final String part in raw.split(RegExp(r'[;\r\n]+'))) {
        final String trimmed = part.trim();
        if (trimmed.isEmpty) {
          continue;
        }
        final int eq = trimmed.indexOf('=');
        if (eq <= 0) {
          continue;
        }
        final String name = trimmed.substring(0, eq).trim();
        final String value = trimmed.substring(eq + 1).trim();
        if (name.isEmpty || value.isEmpty) {
          continue;
        }
        try {
          result.add(Cookie(name, value));
        } catch (_) {
          // Ignore malformed token without logging sensitive values.
        }
      }
    } else if (raw is List) {
      for (final Object? item in raw) {
        if (item is Cookie) {
          result.add(item);
        } else if (item is Map) {
          final String name = item['name']?.toString().trim() ?? '';
          final String value = item['value']?.toString().trim() ?? '';
          if (name.isEmpty || value.isEmpty) {
            continue;
          }
          try {
            result.add(Cookie(name, value));
          } catch (_) {}
        }
      }
    } else if (raw is Map) {
      raw.forEach((Object? key, Object? value) {
        final String name = key?.toString().trim() ?? '';
        final String val = value?.toString().trim() ?? '';
        if (name.isNotEmpty && val.isNotEmpty) {
          try {
            result.add(Cookie(name, val));
          } catch (_) {}
        }
      });
    }
    return result;
  }

  /// Parses an EH numeric token like `12,345`, `12k`, `1.5k`, `2000`.
  static int? parseEhNumber(String? raw) {
    if (raw == null) {
      return null;
    }
    final String cleaned = raw.replaceAll(',', '').replaceAll(' ', '').trim().toLowerCase();
    if (cleaned.isEmpty) {
      return null;
    }
    if (cleaned.endsWith('k')) {
      final double? base = double.tryParse(cleaned.substring(0, cleaned.length - 1));
      return base == null ? null : (base * 1000).round();
    }
    if (cleaned.endsWith('m')) {
      final double? base = double.tryParse(cleaned.substring(0, cleaned.length - 1));
      return base == null ? null : (base * 1000000).round();
    }
    return int.tryParse(cleaned);
  }

  /// Parses Credits and GP from `exchange.php?t=gp`, `home.php`, or general EH HTML.
  static ({int? credits, int? gp}) parseCreditsAndGp(String html) {
    if (html.isEmpty) {
      return (credits: null, gp: null);
    }
    final Document document = parse(html);

    int? credits;
    int? gp;

    // 1. Standard exchange.php?t=gp structure (#buyform / #sellform siblings).
    final String? creditDesc =
        document.querySelector('#buyform')?.parent?.nextElementSibling?.text;
    final String? gpDesc =
        document.querySelector('#sellform')?.parent?.nextElementSibling?.text;

    if (creditDesc != null) {
      final Match? m = RegExp(
        r'([\d,]+(?:\.\d+)?\s*[kKmM]?)\s*Credits',
        caseSensitive: false,
      ).firstMatch(creditDesc);
      credits = parseEhNumber(m?.group(1));
    }
    if (gpDesc != null) {
      final Match? m = RegExp(
        r'([\d,]+(?:\.\d+)?\s*[kKmM]?)\s*GP',
        caseSensitive: false,
      ).firstMatch(gpDesc);
      gp = parseEhNumber(m?.group(1));
    }

    // 2. Fallback: scan text (e.g. home.php / exchange page variations / Available: X Credits / Y GP).
    final String bodyText = document.body?.text ?? html;
    if (credits == null) {
      final Match? m = RegExp(
        r'(?:Available|Current(?:ly)?(?:\s+have)?|You\s+have)?[:\s]*([\d,]+(?:\.\d+)?\s*[kKmM]?)\s*Credits\b',
        caseSensitive: false,
      ).firstMatch(bodyText);
      credits = parseEhNumber(m?.group(1));
    }
    if (gp == null) {
      final Match? m = RegExp(
        r'(?:Available|Current(?:ly)?(?:\s+have)?|You\s+have)?[:\s]*([\d,]+(?:\.\d+)?\s*[kKmM]?)\s*GP\b',
        caseSensitive: false,
      ).firstMatch(bodyText);
      gp = parseEhNumber(m?.group(1));
    }

    return (credits: credits, gp: gp);
  }

  /// Parses Dawn of a New Day event banner from `news.php` HTML.
  static ({String? dawnInfo, String? hvUrl, int? gainedCredits, int? gainedGp})
      parseNewsDawnEvent(String html) {
    if (html.isEmpty) {
      return (dawnInfo: null, hvUrl: null, gainedCredits: null, gainedGp: null);
    }
    final Document document = parse(html);
    final Element? eventPane = document.querySelector('#eventpane');
    if (eventPane == null) {
      return (dawnInfo: null, hvUrl: null, gainedCredits: null, gainedGp: null);
    }
    final String? hvUrl =
        eventPane.querySelector('div > a')?.attributes['href'];
    final List<Element> paragraphs = eventPane.querySelectorAll('div > p');
    String? dawnInfo;
    if (paragraphs.length >= 2) {
      dawnInfo = paragraphs[1].text.trim();
    } else if (paragraphs.isNotEmpty) {
      dawnInfo = paragraphs.first.text.trim();
    } else {
      final String paneText = eventPane.text.trim();
      if (paneText.isNotEmpty) {
        dawnInfo = paneText;
      }
    }

    int? gainedCredits;
    int? gainedGp;
    if (dawnInfo != null && dawnInfo.isNotEmpty) {
      final Match? cm = RegExp(
        r'([\d,]+(?:\.\d+)?\s*[kKmM]?)\s*Credits\b',
        caseSensitive: false,
      ).firstMatch(dawnInfo);
      final Match? gm = RegExp(
        r'([\d,]+(?:\.\d+)?\s*[kKmM]?)\s*GP\b',
        caseSensitive: false,
      ).firstMatch(dawnInfo);
      gainedCredits = parseEhNumber(cm?.group(1));
      gainedGp = parseEhNumber(gm?.group(1));
    }

    return (
      dawnInfo: dawnInfo,
      hvUrl: hvUrl,
      gainedCredits: gainedCredits,
      gainedGp: gainedGp,
    );
  }

  /// Parses Image Limit usage (`You are currently at X towards a limit of Y`)
  /// from `home.php` HTML for both regular and donator accounts.
  static ({int? used, int? max}) parseImageLimit(String html) {
    if (html.isEmpty) {
      return (used: null, max: null);
    }
    final Document document = parse(html);
    final String bodyText = document.body?.text ?? html;
    final Match? m = RegExp(
      r'currently\s+at\s*([\d,]+)\s*towards\s+a\s+limit\s+of\s*([\d,]+)',
      caseSensitive: false,
    ).firstMatch(bodyText);
    if (m != null) {
      return (used: parseEhNumber(m.group(1)), max: parseEhNumber(m.group(2)));
    }
    final List<Element> strongs = document.querySelectorAll(
      '.stuffbox > .homebox > p > strong',
    );
    if (strongs.length >= 2) {
      final int? used = parseEhNumber(strongs[0].text);
      final int? max = parseEhNumber(
        strongs.length >= 3 ? strongs[2].text : strongs[1].text,
      );
      if (used != null && max != null) {
        return (used: used, max: max);
      }
    }
    return (used: null, max: null);
  }

  /// The site answers a blocked address with one line of plain text.
  static bool looksLikeBanned(String body) {
    final String text = body.trimLeft();
    return text.startsWith('Your IP address') ||
        text.startsWith('This IP address');
  }

  /// Whether this is a page of the site, not an empty answer, an error
  /// message or the check page of a proxy in front of it.
  static bool looksLikeSitePage(String body) {
    final String lower = body.toLowerCase();
    return lower.contains('<') &&
        !lower.contains('page load has been aborted') &&
        !lower.contains('<title>just a moment') &&
        !lower.contains('cf-error-details');
  }

  /// Parses `https://e-hentai.org/exchange.php?t=gp` for balances, the lowest
  /// Ask price (Credits per kGP), and `#buyform` hidden/default fields.
  static GpExchangePageInfo parseGpExchangePage(String html) {
    if (html.isEmpty) {
      return const GpExchangePageInfo();
    }
    final ({int? credits, int? gp}) balances = parseCreditsAndGp(html);
    final Document document = parse(html);

    // 1. Collect all form inputs inside #buyform (preserves hidden/CSRF fields).
    final Map<String, String> buyFormFields = <String, String>{};
    final Element? buyForm = document.querySelector('#buyform');
    if (buyForm != null) {
      for (final Element input in buyForm.querySelectorAll('input')) {
        final String? name = input.attributes['name']?.trim();
        if (name == null || name.isEmpty) {
          continue;
        }
        final String value = input.attributes['value'] ?? '';
        buyFormFields[name] = value;
      }
    }

    // 2. Find lowest Ask price (Credits per kGP).
    int? lowestAsk;
    void considerPrice(int? price) {
      if (price != null && price > 0) {
        if (lowestAsk == null || price < lowestAsk!) {
          lowestAsk = price;
        }
      }
    }

    // Check explicit Ask table (#ask, or table near an Ask heading, or `.et`).
    final List<Element> askContainers = <Element>[
      ...document.querySelectorAll('#ask'),
      ...document.querySelectorAll('.et'),
    ];
    for (final Element container in askContainers) {
      for (final Element row in container.querySelectorAll('tr')) {
        final String rowText = row.text;
        // Pattern: "100 kGP @ 230 Credits" or "100 kGP @ 230 C"
        final Match? atMatch = RegExp(
          r'[\d,]+\s*kGP\s*@\s*([\d,]+)\s*(?:Credits|C)\b',
          caseSensitive: false,
        ).firstMatch(rowText);
        if (atMatch != null) {
          considerPrice(parseEhNumber(atMatch.group(1)));
          continue;
        }
        // Pattern in Ask table cells: e.g. "230 C" or "230 Credits"
        for (final Element td in row.querySelectorAll('td')) {
          final String cellText = td.text.trim();
          final Match? cellMatch = RegExp(
            r'^([\d,]+)\s*(?:Credits|C)$',
            caseSensitive: false,
          ).firstMatch(cellText);
          if (cellMatch != null) {
            considerPrice(parseEhNumber(cellMatch.group(1)));
          }
        }
      }
    }

    // Fallback: regex on body text ("Lowest Ask: 230 C" / "100 kGP @ 230 C").
    if (lowestAsk == null) {
      final String bodyText = document.body?.text ?? html;
      for (final Match m in RegExp(
        r'[\d,]+\s*kGP\s*@\s*([\d,]+)\s*(?:Credits|C)\b',
        caseSensitive: false,
      ).allMatches(bodyText)) {
        considerPrice(parseEhNumber(m.group(1)));
      }
    }
    if (lowestAsk == null) {
      final String bodyText = document.body?.text ?? html;
      final Match? m = RegExp(
        r'(?:Lowest\s+Ask|Ask\s+Price|Current\s+Ask)[:\s]*([\d,]+)\s*(?:Credits|C)?',
        caseSensitive: false,
      ).firstMatch(bodyText);
      considerPrice(parseEhNumber(m?.group(1)));
    }

    // Final fallback: pre-filled `bid` input value inside `#buyform`.
    if (lowestAsk == null && buyFormFields.containsKey('bid')) {
      considerPrice(parseEhNumber(buyFormFields['bid']));
    }

    return GpExchangePageInfo(
      credits: balances.credits,
      gp: balances.gp,
      lowestAskCreditsPerKgp: lowestAsk,
      buyFormFields: Map<String, String>.unmodifiable(buyFormFields),
    );
  }

  /// Heuristic detection of an expired/logged-out EH session page.
  static bool looksLikeAuthExpired(String html) {
    final String lower = html.toLowerCase();
    return lower.contains('this page requires you to log on') ||
        lower.contains('you are not logged in') ||
        lower.contains('act=login&code=01');
  }
}
