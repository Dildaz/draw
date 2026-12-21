import 'dart:async';
import 'dart:io' show Platform;
import 'package:app_tracking_transparency/app_tracking_transparency.dart';
import 'package:flutter/foundation.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

/// Replace the production ad unit IDs below with your real AdMob IDs
/// before submitting to the App Store / Google Play.
/// Debug builds ALWAYS use Google's official test ad unit IDs to protect
/// your AdMob account from invalid-traffic policy violations.
class AdConfig {
  static const String _iosTestAppOpen = 'ca-app-pub-3940256099942544/5575463023';
  static const String _iosTestBanner = 'ca-app-pub-3940256099942544/2435281174';
  static const String _iosTestInterstitial = 'ca-app-pub-3940256099942544/4411468910';
  static const String _iosTestRewarded = 'ca-app-pub-3940256099942544/1712485313';

  static const String _androidTestAppOpen = 'ca-app-pub-3940256099942544/9257395921';
  static const String _androidTestBanner = 'ca-app-pub-3940256099942544/9214589741';
  static const String _androidTestInterstitial = 'ca-app-pub-3940256099942544/1033173712';
  static const String _androidTestRewarded = 'ca-app-pub-3940256099942544/5224354917';

  // Production AdMob unit IDs (used automatically in release builds via kReleaseMode).
  static const String _iosProdAppOpen = 'ca-app-pub-6687779687898901/9761277542';
  static const String _iosProdBanner = 'ca-app-pub-6687779687898901/4890047670';
  static const String _iosProdInterstitial = 'ca-app-pub-6687779687898901/2263884339';
  static const String _iosProdRewarded = 'ca-app-pub-6687779687898901/7209292518';

  static const String _androidProdAppOpen = _androidTestAppOpen;
  static const String _androidProdBanner = _androidTestBanner;
  static const String _androidProdInterstitial = _androidTestInterstitial;
  static const String _androidProdRewarded = _androidTestRewarded;

  static String get appOpenUnitId {
    if (!kReleaseMode) {
      return Platform.isIOS ? _iosTestAppOpen : _androidTestAppOpen;
    }
    return Platform.isIOS ? _iosProdAppOpen : _androidProdAppOpen;
  }

  static String get bannerUnitId {
    if (!kReleaseMode) {
      return Platform.isIOS ? _iosTestBanner : _androidTestBanner;
    }
    return Platform.isIOS ? _iosProdBanner : _androidProdBanner;
  }

  static String get interstitialUnitId {
    if (!kReleaseMode) {
      return Platform.isIOS ? _iosTestInterstitial : _androidTestInterstitial;
    }
    return Platform.isIOS ? _iosProdInterstitial : _androidProdInterstitial;
  }

  static String get rewardedUnitId {
    if (!kReleaseMode) {
      return Platform.isIOS ? _iosTestRewarded : _androidTestRewarded;
    }
    return Platform.isIOS ? _iosProdRewarded : _androidProdRewarded;
  }
}

/// Google AdMob & UMP/ATT manager supporting:
/// - App Open ads (launch & resume)
/// - Adaptive Banner ads
/// - Interstitial ads (category switch, start drawing, post-drawing transition)
/// - Rewarded Video ads (Next step & 3-ad buddy lesson unlock)
class AdService {
  bool _initialized = false;
  bool _canRequestAds = false;
  bool _nonPersonalizedAds = true;
  bool _privacyOptionsRequired = false;
  bool _isShowingFullScreenAd = false;

  // App Open
  AppOpenAd? _appOpenAd;
  bool _isLoadingAppOpen = false;
  DateTime? _appOpenLoadTime;
  bool _shownInitialAppOpen = false;
  static const Duration _appOpenMaxCacheDuration = Duration(hours: 4);

  // Interstitial
  InterstitialAd? _interstitialAd;
  bool _isLoadingInterstitial = false;
  DateTime? _lastInterstitialShownAt;
  int _completedDrawingsSinceAd = 0;
  static const int _drawingsBetweenInterstitials = 3;
  static const Duration _interstitialCooldown = Duration(minutes: 2);

  // Rewarded
  RewardedAd? _rewardedAd;
  bool _isLoadingRewarded = false;

  bool get isMobilePlatform => !kIsWeb && (Platform.isIOS || Platform.isAndroid);
  bool get canRequestAds => _canRequestAds;
  bool get isPrivacyOptionsRequired => _privacyOptionsRequired;

  AdRequest buildAdRequest() => AdRequest(nonPersonalizedAds: _nonPersonalizedAds);

  /// Initializes UMP consent, iOS ATT (if age-appropriate), and MobileAds SDK.
  Future<void> initialize({required String ageGroup}) async {
    if (!isMobilePlatform || _initialized) return;

    final isChild = ageGroup == 'Under 12';
    final isTeen = ageGroup == '13 - 17';

    // 1. Gather Google UMP consent (GDPR/CCPA)
    await _gatherConsent(tagForUnderAgeOfConsent: isChild || isTeen);

    // 2. Request iOS App Tracking Transparency ONLY for non-children (Apple Kids policy)
    if (Platform.isIOS && !isChild) {
      try {
        final status = await AppTrackingTransparency.trackingAuthorizationStatus;
        if (status == TrackingStatus.notDetermined) {
          await Future.delayed(const Duration(milliseconds: 500));
          final result = await AppTrackingTransparency.requestTrackingAuthorization();
          _nonPersonalizedAds = result != TrackingStatus.authorized;
        } else {
          _nonPersonalizedAds = status != TrackingStatus.authorized;
        }
      } catch (_) {
        _nonPersonalizedAds = true;
      }
    } else if (isChild) {
      _nonPersonalizedAds = true;
    }

    // 3. Configure age-appropriate AdMob RequestConfiguration before initializing
    final config = RequestConfiguration(
      ageRestrictedTreatment: isChild
          ? AgeRestrictedTreatment.child
          : (isTeen ? AgeRestrictedTreatment.teen : AgeRestrictedTreatment.unspecified),
      maxAdContentRating: isChild
          ? MaxAdContentRating.g
          : (isTeen ? MaxAdContentRating.pg : MaxAdContentRating.t),
    );
    await MobileAds.instance.updateRequestConfiguration(config);

    // 4. Initialize Google Mobile Ads SDK if consent allows
    if (_canRequestAds) {
      await MobileAds.instance.initialize();
      _initialized = true;
      _preloadAppOpen(showWhenLoaded: !_shownInitialAppOpen);
      _preloadInterstitial();
      _preloadRewarded();
    }
  }

  Future<void> _gatherConsent({required bool tagForUnderAgeOfConsent}) async {
    final completer = Completer<void>();
    final params = ConsentRequestParameters(
      tagForUnderAgeOfConsent: tagForUnderAgeOfConsent,
    );

    ConsentInformation.instance.requestConsentInfoUpdate(
      params,
      () async {
        try {
          ConsentForm.loadAndShowConsentFormIfRequired((formError) async {
            await _refreshConsentFlags();
            if (!completer.isCompleted) completer.complete();
          });
        } catch (_) {
          await _refreshConsentFlags();
          if (!completer.isCompleted) completer.complete();
        }
      },
      (error) async {
        await _refreshConsentFlags();
        if (!completer.isCompleted) completer.complete();
      },
    );

    await completer.future.timeout(
      const Duration(seconds: 6),
      onTimeout: () {
        _canRequestAds = true;
      },
    );
  }

  Future<void> _refreshConsentFlags() async {
    try {
      _canRequestAds = await ConsentInformation.instance.canRequestAds();
      final privacyStatus =
          await ConsentInformation.instance.getPrivacyOptionsRequirementStatus();
      _privacyOptionsRequired =
          privacyStatus == PrivacyOptionsRequirementStatus.required;
    } catch (_) {
      _canRequestAds = true;
      _privacyOptionsRequired = false;
    }
  }

  /// Opens the Google UMP privacy options form (required in Settings for GDPR users).
  Future<void> showPrivacyOptionsForm() async {
    if (!isMobilePlatform) return;
    final completer = Completer<void>();
    ConsentForm.showPrivacyOptionsForm((formError) async {
      await _refreshConsentFlags();
      if (!completer.isCompleted) completer.complete();
    });
    await completer.future;
  }

  // ---------------------------------------------------------------------------
  // App Open Ad
  // ---------------------------------------------------------------------------

  bool get _isAppOpenAdAvailable =>
      _appOpenAd != null &&
      _appOpenLoadTime != null &&
      DateTime.now().difference(_appOpenLoadTime!) < _appOpenMaxCacheDuration;

  void _preloadAppOpen({bool showWhenLoaded = false}) {
    if (!isMobilePlatform || !_initialized || !_canRequestAds) return;
    if (_isLoadingAppOpen || _isAppOpenAdAvailable) return;
    _isLoadingAppOpen = true;

    AppOpenAd.load(
      adUnitId: AdConfig.appOpenUnitId,
      request: buildAdRequest(),
      adLoadCallback: AppOpenAdLoadCallback(
        onAdLoaded: (ad) {
          _isLoadingAppOpen = false;
          _appOpenAd = ad;
          _appOpenLoadTime = DateTime.now();
          if (showWhenLoaded && !_shownInitialAppOpen && !_isShowingFullScreenAd) {
            _shownInitialAppOpen = true;
            showAppOpenAdIfAvailable();
          }
        },
        onAdFailedToLoad: (_) {
          _isLoadingAppOpen = false;
          _appOpenAd = null;
          _appOpenLoadTime = null;
        },
      ),
    );
  }

  Future<void> showAppOpenAdIfAvailable() async {
    if (!isMobilePlatform || !_initialized || !_canRequestAds) return;
    if (_isShowingFullScreenAd) return;

    if (!_isAppOpenAdAvailable) {
      _appOpenAd?.dispose();
      _appOpenAd = null;
      _appOpenLoadTime = null;
      _preloadAppOpen();
      return;
    }

    final ad = _appOpenAd!;
    _appOpenAd = null;
    _appOpenLoadTime = null;
    _isShowingFullScreenAd = true;
    _shownInitialAppOpen = true;

    final completer = Completer<void>();
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) {
        ad.dispose();
        _isShowingFullScreenAd = false;
        _preloadAppOpen();
        if (!completer.isCompleted) completer.complete();
      },
      onAdFailedToShowFullScreenContent: (ad, _) {
        ad.dispose();
        _isShowingFullScreenAd = false;
        _preloadAppOpen();
        if (!completer.isCompleted) completer.complete();
      },
    );
    await ad.show();
    await completer.future;
  }

  // ---------------------------------------------------------------------------
  // Interstitial Ad
  // ---------------------------------------------------------------------------

  void _preloadInterstitial() {
    if (!isMobilePlatform || !_initialized || !_canRequestAds) return;
    if (_isLoadingInterstitial || _interstitialAd != null) return;
    _isLoadingInterstitial = true;

    InterstitialAd.load(
      adUnitId: AdConfig.interstitialUnitId,
      request: buildAdRequest(),
      adLoadCallback: InterstitialAdLoadCallback(
        onAdLoaded: (ad) {
          _isLoadingInterstitial = false;
          _interstitialAd = ad;
          ad.setImmersiveMode(true);
        },
        onAdFailedToLoad: (_) {
          _isLoadingInterstitial = false;
          _interstitialAd = null;
        },
      ),
    );
  }

  /// Shows an interstitial ad immediately if loaded (used before switching
  /// categories or starting a drawing). Returns cleanly if no ad is ready.
  Future<void> showInterstitial() async {
    if (!isMobilePlatform || !_initialized || !_canRequestAds) return;
    if (_isShowingFullScreenAd) return;

    final ad = _interstitialAd;
    if (ad == null) {
      _preloadInterstitial();
      return;
    }

    _interstitialAd = null;
    _isShowingFullScreenAd = true;
    _lastInterstitialShownAt = DateTime.now();

    final completer = Completer<void>();
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) {
        ad.dispose();
        _isShowingFullScreenAd = false;
        _preloadInterstitial();
        if (!completer.isCompleted) completer.complete();
      },
      onAdFailedToShowFullScreenContent: (ad, _) {
        ad.dispose();
        _isShowingFullScreenAd = false;
        _preloadInterstitial();
        if (!completer.isCompleted) completer.complete();
      },
    );
    await ad.show();
    await completer.future;
  }

  /// Call at a natural transition AFTER completing a drawing (e.g., tapping Home
  /// or Draw Again on ResultPage). Never interrupts active drawing.
  Future<void> maybeShowInterstitialAfterDrawing() async {
    if (!isMobilePlatform || !_initialized || !_canRequestAds) return;

    _completedDrawingsSinceAd++;
    if (_completedDrawingsSinceAd < _drawingsBetweenInterstitials) {
      _preloadInterstitial();
      return;
    }

    final now = DateTime.now();
    if (_lastInterstitialShownAt != null &&
        now.difference(_lastInterstitialShownAt!) < _interstitialCooldown) {
      return;
    }

    if (_interstitialAd == null) {
      _preloadInterstitial();
      return;
    }

    _completedDrawingsSinceAd = 0;
    await showInterstitial();
  }

  // ---------------------------------------------------------------------------
  // Rewarded Video Ad
  // ---------------------------------------------------------------------------

  void _preloadRewarded() {
    if (!isMobilePlatform || !_initialized || !_canRequestAds) return;
    if (_isLoadingRewarded || _rewardedAd != null) return;
    _isLoadingRewarded = true;

    RewardedAd.load(
      adUnitId: AdConfig.rewardedUnitId,
      request: buildAdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) {
          _isLoadingRewarded = false;
          _rewardedAd = ad;
          ad.setImmersiveMode(true);
        },
        onAdFailedToLoad: (_) {
          _isLoadingRewarded = false;
          _rewardedAd = null;
        },
      ),
    );
  }

  /// Shows a rewarded video ad.
  /// - Returns `true` when the user earned the reward (or when ads are unavailable
  ///   on web/desktop/offline so the user is never soft-locked).
  /// - Returns `false` if an ad was shown and the user dismissed it before earning the reward.
  Future<bool> showRewardedAd({bool allowSkipWhenUnavailable = true}) async {
    if (!isMobilePlatform || !_initialized || !_canRequestAds) {
      return allowSkipWhenUnavailable;
    }
    if (_isShowingFullScreenAd) {
      return false;
    }

    final ad = _rewardedAd;
    if (ad == null) {
      _preloadRewarded();
      return allowSkipWhenUnavailable;
    }

    _rewardedAd = null;
    _isShowingFullScreenAd = true;
    var earned = false;
    final completer = Completer<bool>();

    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) {
        ad.dispose();
        _isShowingFullScreenAd = false;
        _preloadRewarded();
        if (!completer.isCompleted) completer.complete(earned);
      },
      onAdFailedToShowFullScreenContent: (ad, _) {
        ad.dispose();
        _isShowingFullScreenAd = false;
        _preloadRewarded();
        if (!completer.isCompleted) completer.complete(allowSkipWhenUnavailable);
      },
    );

    await ad.show(
      onUserEarnedReward: (_, _) {
        earned = true;
      },
    );

    return completer.future;
  }

  void dispose() {
    _appOpenAd?.dispose();
    _appOpenAd = null;
    _interstitialAd?.dispose();
    _interstitialAd = null;
    _rewardedAd?.dispose();
    _rewardedAd = null;
  }
}
