import 'package:flutter_map/flutter_map.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../app/routes.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../core/widgets/camp_bottom_nav.dart';
import '../../../dashboard/presentation/widgets/ride_summary_sheet.dart';
import '../../../garage/services/fuel_tracker_service.dart';
import '../../controllers/navigation_controller.dart';
import '../../domain/geocoding_service.dart';
import '../../domain/location_service.dart';
import '../widgets/nav_active_bottom_bar.dart';
import '../widgets/nav_active_navigation_overlay.dart';
import '../widgets/nav_arrived_sheet.dart';
import '../widgets/nav_compass_button.dart';
import '../widgets/nav_location_sheet.dart';
import '../widgets/nav_map_controls.dart';
import '../widgets/nav_map_view.dart';
import '../widgets/nav_permission_banner.dart';
import '../widgets/nav_riding_bottom_bar.dart';
import '../widgets/nav_riding_turn_banner.dart';
import '../widgets/nav_route_preview_panel.dart';
import '../widgets/nav_route_preview_sheet.dart';
import '../widgets/nav_search_bar.dart';
import '../widgets/nav_speed_bubble.dart';
import '../widgets/nav_turn_banner.dart';

/// Preset locations for quick navigation previews.
/// Rebuilt Navigation Map Screen matching the 3-state design:
/// State 1: Default map with search bar, controls & "Your Location" sheet
/// State 2: Route preview with waypoints, swap, fuel estimate & Start button
/// State 3: Active navigation with turn banner, speedometer, Google Maps link, and bottom bar
class NavigationMapScreen extends StatefulWidget {
  const NavigationMapScreen({
    super.key,
    this.initialDestination,
    this.onNavigateToHome,
    this.controller,
    this.locationService,
    this.tileProvider,
  });

  final PlaceSearchResult? initialDestination;
  final VoidCallback? onNavigateToHome;
  final NavigationController? controller;
  final LocationService? locationService;
  final TileProvider? tileProvider;

  @override
  State<NavigationMapScreen> createState() => _NavigationMapScreenState();
}

class _NavigationMapScreenState extends State<NavigationMapScreen>
    with WidgetsBindingObserver {
  late final NavigationController _controller;
  late final LocationService _locationService;
  late final MapController _mapController;
  bool _ownsController = false;
  bool _isMapReady = false;
  bool _autoCenterScheduled = false;
  bool _hasOpenedInitialDestination = false;

  /// Whether Maps should perform its one-time idle auto-center onto the rider.
  bool get _canAutoCenterIdle =>
      _isMapReady &&
      !_controller.hasAutoCenteredOnOpen &&
      _controller.isScreenCentered &&
      !_controller.permissionDenied &&
      _controller.isLocationServiceEnabled &&
      _controller.currentPosition != null &&
      _controller.state == NavigationState.idle &&
      _controller.destination == null &&
      widget.initialDestination == null &&
      !_hasOpenedInitialDestination &&
      !FuelTrackerService.instance.isRiding;

  void _scheduleAutoCenterIfNeeded() {
    if (_autoCenterScheduled || !_canAutoCenterIdle) return;
    _autoCenterScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _autoCenterScheduled = false;
      if (!mounted || !_canAutoCenterIdle) return;
      final target = _controller.currentPosition!.toLatLng();
      _controller.markAutoCenteredOnOpen(
        target,
        zoom: NavigationController.defaultMapZoom,
      );
      _mapController.moveAndRotate(
        target,
        NavigationController.defaultMapZoom,
        0.0,
      );
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _mapController = MapController();
    _locationService = widget.locationService ?? const GeolocatorLocationService();

    if (widget.controller != null) {
      _controller = widget.controller!;
      _controller.checkLocationPermissionAndStart();
    } else {
      _ownsController = false;
      _controller = NavigationController.instance;
      _controller.initialize();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_hasOpenedInitialDestination) {
      final modalDest = ModalRoute.of(context)?.settings.arguments;
      final dest = widget.initialDestination ??
          (modalDest is PlaceSearchResult ? modalDest : null);
      if (dest != null) {
        _hasOpenedInitialDestination = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _previewDestination(dest);
          }
        });
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_ownsController) {
      _controller.dispose();
    }
    _mapController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Silently check location service status upon returning to foreground.
      // Shows non-blocking banner if location is off; never shows a blocking dialog.
      _controller.checkLocationPermissionAndStart();
    }
  }

  /// Shows the standard floating refusal snackbar when route preview is blocked
  /// because turn-by-turn navigation is already active.
  void _showNavigationActiveRefusal([String? message]) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            message ?? 'Finish or stop your current navigation first',
          ),
          backgroundColor: AppColors.darkCharcoal,
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  /// Opens a route preview through [NavigationController.previewRoute] and
  /// fits the camera to the resulting route polyline once available.
  /// Shows a clear refusal message if active navigation blocks the preview.
  Future<void> _previewDestination(PlaceSearchResult destination) async {
    final result = await _controller.previewRoute(destination);
    if (!mounted) return;
    if (result.isSuccess) {
      _fitRouteBounds();
    } else if (result.status == RoutePreviewStatus.navigationAlreadyActive) {
      _showNavigationActiveRefusal(result.errorMessage);
    }
  }

  void _openDefaultDirections() {
    // Check active navigation first so a refusal never falls through to the
    // empty-saved-places hint.
    if (_controller.state == NavigationState.navigating) {
      _showNavigationActiveRefusal();
      return;
    }
    if (_controller.savedPlaces.isNotEmpty) {
      _previewDestination(_controller.savedPlaces.first);
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Search or select a destination to preview route'),
          backgroundColor: AppColors.darkCharcoal,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  void _fitRouteBounds() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_controller.route != null && _controller.route!.polyline.isNotEmpty) {
        final bounds = LatLngBounds.fromPoints(_controller.route!.polyline);
        _mapController.fitCamera(
          CameraFit.bounds(
            bounds: bounds,
            padding: const EdgeInsets.fromLTRB(50, 180, 50, 220),
          ),
        );
      }
    });
  }

  void _handleBack() {
    if (_controller.state == NavigationState.previewing) {
      _controller.cancelRoutePreview();
      return;
    }
    if (_controller.state == NavigationState.arrived) {
      _controller.dismissArrived();
      return;
    }
    // Leaving the Maps screen never ends navigation and never shows the dialog.
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      CampBottomNav.navigateToTab(context, CampTab.home);
    }
  }

  /// Finishes the active tracked ride from the "Tracking ride" chip and presents
  /// the ride summary sheet (or a short-ride notice if under 0.1 km).
  Future<void> _finishRideFromChip() async {
    await RideSummarySheet.finishRideAndShowSummary(
      context,
      onFinished: () {
        if (_controller.state == NavigationState.arrived) {
          _controller.dismissArrived();
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final viewportHeight = MediaQuery.sizeOf(context).height;
    _controller.setViewportHeight(viewportHeight);

    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final state = _controller.state;
        final isNavigating = state == NavigationState.navigating;
        final isPreviewing = state == NavigationState.previewing;
        final isArrived = state == NavigationState.arrived;
        final isRidingState = isNavigating && _controller.hasStartedMoving;
        final isReadyNavState = isNavigating && !_controller.hasStartedMoving;

        if (_controller.trackingWarningMessage != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final msg = _controller.trackingWarningMessage;
            if (msg != null) {
              _controller.clearTrackingWarning();
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    msg,
                    style: GoogleFonts.manrope(fontWeight: FontWeight.w600),
                  ),
                  backgroundColor: AppColors.darkCharcoal,
                  behavior: SnackBarBehavior.floating,
                  duration: const Duration(seconds: 4),
                ),
              );
            }
          });
        }

        // Auto-center and rotate camera during navigation when in follow mode
        if (isNavigating && _controller.isScreenCentered) {
          if (_isMapReady) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && _isMapReady) {
                _mapController.moveAndRotate(
                  _controller.cameraCenterForViewportHeight(viewportHeight),
                  _controller.targetZoom,
                  _controller.mapRotationDegrees,
                );
              }
            });
          }
        } else {
          _scheduleAutoCenterIfNeeded();
        }

        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) {
              _handleBack();
            }
          },
          child: Scaffold(
            backgroundColor: const Color(0xFF141210),
            body: Stack(
              fit: StackFit.expand,
              children: [
                // ── 1. Fullscreen Map Canvas ─────────────────────────────────
                Positioned.fill(
                  child: NavMapView(
                    controller: _controller,
                    mapController: _mapController,
                    tileProvider: widget.tileProvider,
                    onMapReady: () {
                      _isMapReady = true;
                      _scheduleAutoCenterIfNeeded();
                    },
                    onTapMap: () {
                      if (_controller.state == NavigationState.arrived) {
                        _controller.dismissArrived();
                      }
                    },
                  ),
                ),

                // ── 2. Top Bar & Panels (State Dependent) ────────────────────
                if (isRidingState)
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: NavRidingTurnBanner(controller: _controller),
                  )
                else
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: SafeArea(
                      bottom: false,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(height: 8),

                          if (state == NavigationState.idle) ...[
                            // State 1: Search Bar
                            NavSearchBar(
                              controller: _controller,
                              onOpenProfile: () {
                                Navigator.of(context).pushNamed(CampRoutes.profile);
                              },
                              onSelectPlace: _previewDestination,
                            ),

                            // Location Permission Alert Banner
                            NavPermissionBanner(
                              controller: _controller,
                              locationService: _locationService,
                            ),
                          ] else if (isPreviewing) ...[
                            // State 2: Route Preview Waypoints Top Card
                            NavRoutePreviewPanel(
                              controller: _controller,
                              onBack: _controller.cancelRoutePreview,
                              onAddStop: () {
                                if (_controller.savedPlaces.length > 1) {
                                  _controller.addStop(_controller.savedPlaces[1]);
                                  _fitRouteBounds();
                                }
                              },
                            ),
                          ] else if (isReadyNavState) ...[
                            // State 3 READY: Turn-by-Turn Maneuver Top Banner
                            NavTurnBanner(controller: _controller),
                          ],
                        ],
                      ),
                    ),
                  ),

                // ── 3. Right Floating Map Controls (State 1 & 2) ─────────────
                if (!isNavigating)
                  Positioned(
                    right: 16,
                    // In idle state, sits directly below search bar with a balanced 12 px gap
                    top: isPreviewing
                        ? 270
                        : MediaQuery.of(context).padding.top + 72,
                    child: NavMapControls(
                      controller: _controller,
                      mapController: _mapController,
                    ),
                  ),

                // ── 4. State 3 Mid Overlay: Speedometer & External Shortcuts ─
                if (isReadyNavState)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 170,
                    child: NavActiveNavigationOverlay(
                      controller: _controller,
                      mapController: _mapController,
                    ),
                  )
                else if (isRidingState)
                  // Bottom-left: Stacked Google Maps + Offline Route Packs + Speed Bubble
                  Positioned(
                    left: 16,
                    bottom: 104,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        NavExternalShortcuts(controller: _controller),
                        const SizedBox(height: 12),
                        NavSpeedBubble(controller: _controller),
                      ],
                    ),
                  ),

                if (!_controller.isScreenCentered &&
                    (isReadyNavState || isRidingState))
                  Positioned(
                    right: 16,
                    bottom: isRidingState ? 104 : 170,
                    child: GestureDetector(
                      key: const ValueKey('nav_recenter_button'),
                      onTap: () {
                        _controller.recenterMap();
                        _mapController.moveAndRotate(
                          _controller.cameraCenterForViewportHeight(viewportHeight),
                          _controller.targetZoom,
                          _controller.mapRotationDegrees,
                        );
                      },
                      behavior: HitTestBehavior.opaque,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF141416),
                          borderRadius: BorderRadius.circular(22),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.25),
                              blurRadius: 12,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.my_location_rounded,
                              color: AppColors.tacticalOrange,
                              size: 18,
                            ),
                            SizedBox(width: 8),
                            Text(
                              'Recenter',
                              style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // ── 4b. Tracking Ride Pill, Weak GPS Chip & Compass Button ────
                ListenableBuilder(
                  listenable: FuelTrackerService.instance,
                  builder: (context, _) {
                    final isRiding = FuelTrackerService.instance.isRiding;
                    final isGpsWeak = _controller.gpsWeak;

                    if (isRidingState) {
                      // RIDING state: top-right under top banner with compass button
                      return Positioned(
                        top: MediaQuery.of(context).padding.top + 104,
                        right: 16,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (isRiding) _buildTrackingRideChip(),
                            if (isRiding && isGpsWeak) const SizedBox(height: 6),
                            if (isGpsWeak) _buildWeakGpsChip(),
                            const SizedBox(height: 10),
                            NavCompassButton(
                              mapController: _mapController,
                              controller: _controller,
                            ),
                          ],
                        ),
                      );
                    }

                    // READY & idle & preview states: top-left below top panels
                    // During Route Preview, do not show the Weak GPS chip to avoid
                    // overlapping the preview card / "Add stop" row.
                    final showWeakGps = isGpsWeak && !isPreviewing;
                    if (!isRiding && !showWeakGps) {
                      return const SizedBox.shrink();
                    }
                    return Positioned(
                      // In idle state, aligns directly below search bar at top + 72 (freed chip space removed)
                      top: MediaQuery.of(context).padding.top +
                          (isNavigating ? 112 : (isPreviewing ? 320 : 72)),
                      left: 16,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (isRiding) _buildTrackingRideChip(),
                          if (isRiding && showWeakGps) const SizedBox(height: 6),
                          if (showWeakGps) _buildWeakGpsChip(),
                        ],
                      ),
                    );
                  },
                ),

                // ── 5. Bottom Sheets & Bars ──────────────────────────────────
                if (isRidingState)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: NavRidingBottomBar(
                      controller: _controller,
                      onConfirmExit: _controller.stopNavigation,
                      onToggleOverview: _fitRouteBounds,
                    ),
                  )
                else
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: isNavigating ? 84 : 80,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // State 1: Collapsed Your Location Card
                        if (state == NavigationState.idle)
                          NavLocationSheet(
                            controller: _controller,
                            onTapDirections: _openDefaultDirections,
                          ),

                        // State 2: Route Preview Metrics & Start Button
                        if (isPreviewing)
                          NavRoutePreviewSheet(
                            controller: _controller,
                            onStartNavigation: () {
                              _controller.startNavigation();
                            },
                            onAddStop: () {
                              if (_controller.savedPlaces.length > 1) {
                                _controller.addStop(_controller.savedPlaces[1]);
                                _fitRouteBounds();
                              }
                            },
                          ),

                        // State 3 READY: Active Guidance Bottom Bar (ETA & Exit Button)
                        if (isReadyNavState)
                          NavActiveBottomBar(
                            controller: _controller,
                            onConfirmExit: _controller.stopNavigation,
                            onToggleOverview: _fitRouteBounds,
                          ),

                        // Arrived Destination Modal Sheet
                        if (isArrived)
                          NavArrivedSheet(
                            controller: _controller,
                            onDone: _controller.dismissArrived,
                          ),
                      ],
                    ),
                  ),

                // ── 6. Bottom Dock Navigation ───────────────────────────────
                if (!isRidingState)
                  const Positioned(
                    left: 0,
                    right: 0,
                    bottom: 24,
                    child: Center(
                      child: CampBottomNav(
                        selected: CampTab.navigation,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildTrackingRideChip() {
    return Container(
      key: const ValueKey('tracking_ride_chip'),
      padding: const EdgeInsets.symmetric(
        horizontal: 10,
        vertical: 5,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFF141416).withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: AppColors.statusGreen.withValues(alpha: 0.6),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.3),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: const BoxDecoration(
              color: AppColors.statusGreen,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            FuelTrackerService.instance.hasNoLocationUpdates
                ? 'Tracking ride • No location updates'
                : 'Tracking ride • ${FuelTrackerService.instance.rideDistanceKm.toStringAsFixed(1)} km',
            style: GoogleFonts.manrope(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(width: 8),
          GestureDetector(
            key: const ValueKey('tracking_ride_chip_finish_button'),
            onTap: _finishRideFromChip,
            behavior: HitTestBehavior.opaque,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 7,
                vertical: 2,
              ),
              decoration: BoxDecoration(
                color: AppColors.tacticalOrange,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                'Finish',
                style: GoogleFonts.manrope(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWeakGpsChip() {
    return Container(
      key: const ValueKey('weak_gps_signal_chip'),
      padding: const EdgeInsets.symmetric(
        horizontal: 10,
        vertical: 5,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFF141416).withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: Colors.amber.withValues(alpha: 0.75),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.3),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.gps_not_fixed_rounded,
            size: 13,
            color: Colors.amber,
          ),
          const SizedBox(width: 6),
          Text(
            'Weak GPS signal',
            style: GoogleFonts.manrope(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: Colors.amber,
            ),
          ),
        ],
      ),
    );
  }
}
