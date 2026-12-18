import 'package:material_ui/material_ui.dart';

/// Central icon set for Shawaf AI.
///
/// Every icon the app renders is named here once, semantically, the same
/// way [AppColors] names colours and [AppTypography] names text styles:
/// screens and widgets reference `AppIcons.<name>`, never a raw `Icons.*`
/// glyph, so an icon can be swapped app-wide from this one file.
///
/// Each entry maps to the exact `IconData` the app has always used; this
/// file changes naming, never rendering. Status keeps reading by icon and
/// label, never by hue (see AppColors).
class AppIcons {
  const AppIcons._();

  // Navigation destinations
  /// Overview destination in the shell navigation.
  static const IconData overview = Icons.space_dashboard_outlined;
  /// Live control destination in the shell navigation.
  static const IconData live = Icons.smart_display_outlined;
  /// Violations destination; also the new-violation alert icon.
  static const IconData violations = Icons.notifications_active_outlined;
  /// Timeline destination in the shell navigation.
  static const IconData timeline = Icons.view_timeline_outlined;
  /// Filled timeline glyph (alternate timeline marker).
  static const IconData timelineFilled = Icons.timeline;
  /// Cameras destination; the standard camera icon app-wide.
  static const IconData camera = Icons.videocam_outlined;
  /// Team (employees) destination in the shell navigation.
  static const IconData team = Icons.people_alt_outlined;
  /// Reports / analytics destination in the shell navigation.
  static const IconData reports = Icons.insights_outlined;
  /// Camera wall destination in the shell navigation.
  static const IconData cameraWall = Icons.grid_view_outlined;
  /// Employee presence destination in the shell navigation.
  static const IconData presence = Icons.how_to_reg_outlined;
  /// NVRs destination in the shell navigation.
  static const IconData nvrs = Icons.dns_outlined;
  /// Sites destination in the shell navigation.
  static const IconData sites = Icons.apartment_outlined;
  /// Filled sites glyph (site marker on cards).
  static const IconData sitesFilled = Icons.business;
  /// Safety zones destination in the shell navigation.
  static const IconData safetyZones = Icons.crop_square_rounded;
  /// Zones & doors (floor-map) destination in the shell navigation.
  static const IconData zonesDoors = Icons.map_outlined;
  /// Safety rules destination in the shell navigation.
  static const IconData safetyRules = Icons.health_and_safety_outlined;
  /// Heatmap destination in the shell navigation.
  static const IconData heatmap = Icons.blur_on_outlined;
  /// Response & uptime destination in the shell navigation.
  static const IconData responseUptime = Icons.timer_outlined;
  /// Diagnostics destination in the shell navigation.
  static const IconData diagnostics = Icons.monitor_heart_outlined;
  /// Audit trail destination in the shell navigation.
  static const IconData auditTrail = Icons.history_edu_outlined;
  /// Production destination; also the site/production marker.
  static const IconData production = Icons.factory_outlined;
  /// Security destination in the shell navigation.
  static const IconData security = Icons.shield_outlined;
  /// Model learning destination in the shell navigation.
  static const IconData modelLearning = Icons.psychology_outlined;
  static const IconData teaching = Icons.school_outlined;
  static const IconData assistant = Icons.chat_bubble_outline;
  static const IconData agent = Icons.radar_outlined;
  /// Settings destination in the shell navigation.
  static const IconData settings = Icons.settings_outlined;
  /// The shell's "More" grid affordance on compact layouts.
  static const IconData moreApps = Icons.apps_rounded;
  /// Inbox-style empty/list marker.
  static const IconData inbox = Icons.inbox_outlined;

  // Status & feedback
  /// Success / all-clear status: reads by icon and label, never by hue (see AppColors).
  static const IconData success = Icons.check_circle_outline;
  /// Error status icon.
  static const IconData error = Icons.error_outline;
  /// Rounded error glyph used by badges and error states.
  static const IconData errorRounded = Icons.error_outline_rounded;
  /// Informational status icon.
  static const IconData info = Icons.info_outline;
  /// Rounded info glyph used by the severity badge.
  static const IconData infoRounded = Icons.info_outline_rounded;
  /// Warning status icon (amber glyph, neutral rendering).
  static const IconData warning = Icons.warning_amber_rounded;
  /// Outlined warning glyph.
  static const IconData warningOutlined = Icons.warning_amber_outlined;
  /// Filled warning glyph used by the severity badge.
  static const IconData warningFilled = Icons.warning_rounded;
  /// Highest-severity marker in the severity badge.
  static const IconData critical = Icons.local_fire_department;
  /// Help / unknown-state icon.
  static const IconData help = Icons.help_outline;
  /// High-priority marker.
  static const IconData priorityHigh = Icons.priority_high_rounded;
  /// Blocked / forbidden marker.
  static const IconData blocked = Icons.block_outlined;
  /// Filled blocked glyph.
  static const IconData blockFilled = Icons.block;
  /// Cancel / dismiss marker.
  static const IconData cancel = Icons.cancel_outlined;
  /// Remove marker.
  static const IconData removeCircle = Icons.remove_circle_outline;
  /// No-account / unidentified marker.
  static const IconData noAccounts = Icons.no_accounts;
  /// Offline / edge-unreachable marker (outlined).
  static const IconData offline = Icons.cloud_off_outlined;
  /// Offline / edge-unreachable marker (filled).
  static const IconData offlineFilled = Icons.cloud_off;
  /// In-progress marker (model training / waiting states).
  static const IconData training = Icons.hourglass_top_outlined;
  /// Auto-renew / syncing marker.
  static const IconData autoRenew = Icons.autorenew_outlined;
  /// Verified marker.
  static const IconData verified = Icons.verified_outlined;
  /// Verified-user marker.
  static const IconData verifiedUser = Icons.verified_user_outlined;

  // Actions
  /// Refresh action.
  static const IconData refresh = Icons.refresh;
  /// Refresh action (rounded glyph).
  static const IconData refreshRounded = Icons.refresh_rounded;
  /// Add action.
  static const IconData add = Icons.add;
  /// Add action (rounded glyph).
  static const IconData addRounded = Icons.add_rounded;
  /// Close action.
  static const IconData close = Icons.close;
  /// Close action (rounded glyph).
  static const IconData closeRounded = Icons.close_rounded;
  /// Clear action.
  static const IconData clear = Icons.clear;
  /// Check / confirm action.
  static const IconData check = Icons.check;
  /// Check / confirm action (rounded glyph; toast confirmations).
  static const IconData checkRounded = Icons.check_rounded;
  /// Delete action.
  static const IconData delete = Icons.delete_outline;
  /// Edit action.
  static const IconData edit = Icons.edit_outlined;
  /// Save action.
  static const IconData save = Icons.save_outlined;
  /// Download action.
  static const IconData download = Icons.download;
  /// Download action (rounded glyph).
  static const IconData downloadRounded = Icons.download_rounded;
  /// Upload-a-file action.
  static const IconData uploadFile = Icons.upload_file_outlined;
  /// Search action / field affordance.
  static const IconData search = Icons.search_rounded;
  /// No-results (search off) marker.
  static const IconData searchOff = Icons.search_off_rounded;
  /// Undo action.
  static const IconData undo = Icons.undo;
  /// Undo action (outlined glyph).
  static const IconData undoOutlined = Icons.undo_outlined;
  /// Open-in-new-window action.
  static const IconData openExternal = Icons.open_in_new;
  /// Enter fullscreen action.
  static const IconData fullscreen = Icons.fullscreen;
  /// Expand-to-full action.
  static const IconData openInFull = Icons.open_in_full;
  /// Overflow ("more") affordance.
  static const IconData more = Icons.more_horiz_rounded;
  /// Expand / dropdown-down affordance.
  static const IconData expandDown = Icons.keyboard_arrow_down_rounded;
  /// Collapse / dropdown-up affordance.
  static const IconData collapseUp = Icons.keyboard_arrow_up_rounded;
  /// Forward disclosure chevron.
  static const IconData chevronRight = Icons.chevron_right;
  /// Forward disclosure chevron (rounded glyph).
  static const IconData chevronRightRounded = Icons.chevron_right_rounded;
  /// Back navigation action.
  static const IconData back = Icons.arrow_back;
  /// Back navigation action (rounded glyph).
  static const IconData backRounded = Icons.arrow_back_rounded;
  /// Forward navigation action (rounded glyph).
  static const IconData forwardRounded = Icons.arrow_forward_rounded;
  /// Zoom in (PTZ pad).
  static const IconData zoomIn = Icons.zoom_in;
  /// Zoom out (PTZ pad).
  static const IconData zoomOut = Icons.zoom_out;
  /// Sign-in action.
  static const IconData login = Icons.login;

  // Cameras, media & PTZ
  /// Filled camera glyph (PTZ pad header, recording states).
  static const IconData cameraFilled = Icons.videocam;
  /// Camera-off / unavailable camera marker.
  static const IconData cameraOff = Icons.videocam_off_outlined;
  /// Snapshot / photo-capture marker.
  static const IconData photoCamera = Icons.photo_camera_outlined;
  /// Alternate camera marker (camera cards).
  static const IconData cameraAlt = Icons.camera_alt_outlined;
  /// Add-a-camera action.
  static const IconData addCamera = Icons.add_a_photo_outlined;
  /// Play (evidence clip) action.
  static const IconData play = Icons.play_arrow_rounded;
  /// Emergency-recording action on live video.
  static const IconData emergencyRecord = Icons.emergency_recording;
  /// Presence radar marker.
  static const IconData radar = Icons.radar_outlined;
  /// Door / tripwire marker in zones.
  static const IconData door = Icons.sensor_door_outlined;
  /// PTZ pad: tilt up.
  static const IconData ptzNorth = Icons.north;
  /// PTZ pad: tilt down.
  static const IconData ptzSouth = Icons.south;
  /// PTZ pad: pan right.
  static const IconData ptzEast = Icons.east;
  /// PTZ pad: pan left.
  static const IconData ptzWest = Icons.west;
  /// PTZ pad: up-right.
  static const IconData ptzNorthEast = Icons.north_east;
  /// PTZ pad: up-left.
  static const IconData ptzNorthWest = Icons.north_west;
  /// PTZ pad: down-right.
  static const IconData ptzSouthEast = Icons.south_east;
  /// PTZ pad: down-left.
  static const IconData ptzSouthWest = Icons.south_west;

  // People, identity & access
  /// Person marker (outlined).
  static const IconData person = Icons.person_outline;
  /// Person marker (filled).
  static const IconData personFilled = Icons.person;
  /// People marker (outlined).
  static const IconData people = Icons.people_outline;
  /// Create-account action.
  static const IconData createAccount = Icons.person_add_alt_outlined;
  /// Add-person action (alternate glyph).
  static const IconData addPerson = Icons.person_add_alt_1;
  /// Identified-person badge (name, ID, department).
  static const IconData idBadge = Icons.badge_outlined;
  /// Lock / permission marker.
  static const IconData lock = Icons.lock_outline;
  /// Show-password affordance.
  static const IconData visibility = Icons.visibility_outlined;
  /// Hide-password affordance.
  static const IconData visibilityOff = Icons.visibility_off_outlined;
  /// Unidentified-face marker.
  static const IconData faceOff = Icons.face_retouching_off_outlined;
  /// Notifications bell (no active alerts).
  static const IconData notifications = Icons.notifications_none_rounded;

  // Zones, production & learning
  /// Freehand zone-drawing marker (filled).
  static const IconData cropFree = Icons.crop_free;
  /// Freehand zone-drawing marker (outlined).
  static const IconData cropFreeOutlined = Icons.crop_free_outlined;
  /// Square zone glyph (legacy zone editor).
  static const IconData safetyZonesSquare = Icons.crop_square;
  /// Add-a-site action.
  static const IconData addSite = Icons.domain_add_outlined;
  /// Location marker.
  static const IconData location = Icons.location_on_outlined;
  /// Pedestrian-walkway zone marker.
  static const IconData pedestrian = Icons.directions_walk_outlined;
  /// Smoking-allowed zone marker.
  static const IconData smokingAllowed = Icons.smoking_rooms_outlined;
  /// Smoking-forbidden zone marker.
  static const IconData smokingForbidden = Icons.smoke_free_outlined;
  /// Vehicle-only zone marker (truck glyph).
  static const IconData vehicle = Icons.local_shipping_outlined;
  /// Gold-set gate / spot-check marker in model learning.
  static const IconData factCheck = Icons.fact_check_outlined;
  /// Candidate-model marker in model learning.
  static const IconData candidateModel = Icons.science_outlined;
  /// Review-queue marker in model learning.
  static const IconData reviewQueue = Icons.rate_review_outlined;
  /// Confidence-percentage chip marker.
  static const IconData confidence = Icons.percent_outlined;
  /// Clean-violations action.
  static const IconData clean = Icons.cleaning_services_outlined;
  /// Event / shift marker.
  static const IconData event = Icons.event_rounded;
  /// Schedule marker (outlined).
  static const IconData schedule = Icons.schedule_outlined;
  /// Schedule marker (rounded).
  static const IconData scheduleRounded = Icons.schedule_rounded;

  // View modes & misc
  /// Grid view mode (rounded glyph).
  static const IconData gridRounded = Icons.grid_view_rounded;
  /// Board (kanban) view mode.
  static const IconData kanbanView = Icons.view_kanban_outlined;
  /// List (table rows) view mode.
  static const IconData tableRows = Icons.table_rows_outlined;
  /// Table view mode.
  static const IconData tableView = Icons.table_view;
  /// Table/chart view mode.
  static const IconData tableChart = Icons.table_chart_outlined;
  /// Plain circle marker (legend / status dot outline).
  static const IconData circle = Icons.circle_outlined;
  /// Selected radio marker.
  static const IconData radioChecked = Icons.radio_button_checked;
  /// Unselected radio marker.
  static const IconData radioUnchecked = Icons.radio_button_unchecked;
  /// Light-theme toggle.
  static const IconData lightMode = Icons.light_mode_outlined;
  /// Dark-theme toggle.
  static const IconData darkMode = Icons.dark_mode_outlined;

}