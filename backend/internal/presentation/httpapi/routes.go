package httpapi

import (
	"github.com/google/uuid"
	"net/http"
	"strings"
)

// RegisterRoutes registers all REST and WebSocket routes
func (s *Server) RegisterRoutes(mux *http.ServeMux) {
	// Operational & Observability
	mux.HandleFunc("/healthz", s.handleHealthz)
	mux.HandleFunc("/metrics", s.authMiddleware(s.handleMetrics))

	// Auth
	mux.HandleFunc("/api/v1/admin/accounts", s.authMiddleware(s.handleAccounts))
	mux.HandleFunc("/api/v1/auth/login", s.handleLogin)
	mux.HandleFunc("/api/v1/auth/refresh", s.handleRefreshToken)
	mux.HandleFunc("/api/v1/auth/logout", s.authMiddleware(s.handleLogout))

	// Sites, Cameras, Zones
	mux.HandleFunc("/api/v1/sites", s.authMiddleware(s.handleSites))
	mux.HandleFunc("/api/v1/cameras", s.authMiddleware(s.handleCameras))
	mux.HandleFunc("/api/v1/audit", s.authMiddleware(s.handleAuditList))
	mux.HandleFunc("/api/v1/security/summary", s.authMiddleware(s.handleSecuritySummary))
	mux.HandleFunc("/api/v1/production/summary", s.authMiddleware(s.handleProductionSummaryRoot))
	mux.HandleFunc("/api/v1/learning/review-queue", s.authMiddleware(s.handleLearningReviewQueue))
	mux.HandleFunc("/api/v1/learning/review-queue/", s.authMiddleware(s.handleLearningReviewItem))
	mux.HandleFunc("/api/v1/learning/model-status", s.authMiddleware(s.handleLearningModelStatus))
	mux.HandleFunc("/api/v1/learning/retrain-jobs", s.authMiddleware(s.handleLearningRetrainJobs))
	mux.HandleFunc("/api/v1/learning/models/promote", s.authMiddleware(s.handleLearningPromote))
	mux.HandleFunc("/api/v1/learning/models/rollback", s.authMiddleware(s.handleLearningRollback))
	mux.HandleFunc("/api/v1/zones", s.authMiddleware(s.handleZones))
	mux.HandleFunc("/api/v1/dashboard/metrics", s.authMiddleware(s.handleGlobalDashboardMetrics))
	mux.HandleFunc("/api/v1/analytics/dashboard", s.authMiddleware(s.handleAnalyticsDashboard))
	mux.HandleFunc("/api/v1/reports/export", s.authMiddleware(s.handleReportsExport))
	mux.HandleFunc("/api/v1/persons/", s.authMiddleware(s.handlePersonProfile))
	mux.HandleFunc("/api/v1/violations", s.authMiddleware(s.handleViolations))
	// The gate lets a media_ticket query value reach the clip/snapshot actions
	// without a Bearer header (media elements cannot send one); the handlers
	// validate the ticket themselves. Everything else takes the Bearer path.
	mux.HandleFunc("/api/v1/violations/", s.mediaTicketGate(s.handleViolationItemSubRoutes))

	// Events & Alerts Inbox
	mux.HandleFunc("/api/v1/events", s.authMiddleware(s.handleEvents))
	mux.HandleFunc("/api/v1/alerts/inbox", s.authMiddleware(s.handleAlertsInbox))
	mux.HandleFunc("/api/v1/alerts/actions", s.authMiddleware(s.handleAlertAction))

	// WebRTC Zero-Trust SDP Proxy
	mux.HandleFunc("/api/v1/webrtc/sdp", s.authMiddleware(s.handleWebRTCSDP))

	// WebSocket single-use ticket and connection
	mux.HandleFunc("/api/v1/ws-ticket", s.authMiddleware(s.handleWSTicket))
	mux.HandleFunc("/api/v1/sites/", s.handleSiteSubRoutes)
	mux.HandleFunc("/api/v1/ws", s.wsHub.HandleWS)

	// Edge Worker Ingestion (HTTP Gateway fallback, authenticated via worker shared secret)
	mux.HandleFunc("/api/v1/edge/events", s.workerAuthMiddleware(s.handleEdgeSubmitEvent))
	mux.HandleFunc("/api/v1/edge/zone-activity", s.workerAuthMiddleware(s.handleEdgeZoneActivity))
	mux.HandleFunc("/api/v1/edge/safety-rules", s.workerAuthMiddleware(s.handleEdgeSafetyRules))
	mux.HandleFunc("/api/v1/edge/safety-capabilities", s.workerAuthMiddleware(s.handleEdgeSafetyCapabilities))
	mux.HandleFunc("/api/v1/edge/safety-signals", s.workerAuthMiddleware(s.handleEdgeSafetySignal))
	mux.HandleFunc("/api/v1/edge/gate-line", s.workerAuthMiddleware(s.handleEdgeGateLine))
	mux.HandleFunc("/api/v1/edge/keep-clear", s.workerAuthMiddleware(s.handleEdgeKeepClear))
	mux.HandleFunc("/api/v1/edge/gate-crossings", s.workerAuthMiddleware(s.handleEdgeGateCrossings))
	mux.HandleFunc("/api/v1/edge/production-snapshots", s.workerAuthMiddleware(s.handleEdgeProductionSnapshot))
	mux.HandleFunc("/api/v1/edge/learning-review-items", s.workerAuthMiddleware(s.handleEdgeLearningReviewItem))
	mux.HandleFunc("/api/v1/edge/learning/drift-flags", s.workerAuthMiddleware(s.handleEdgeDriftFlag))
	mux.HandleFunc("/api/v1/edge/learning/retrain-check", s.workerAuthMiddleware(s.handleEdgeRetrainCheck))
	mux.HandleFunc("/api/v1/edge/learning/retrain-jobs/", s.workerAuthMiddleware(s.handleEdgeRetrainJob))
	mux.HandleFunc("/api/v1/edge/learning/gate-evaluations", s.workerAuthMiddleware(s.handleEdgeGateEvaluation))
	mux.HandleFunc("/api/v1/edge/learning/rollback-check", s.workerAuthMiddleware(s.handleEdgeRollbackCheck))
	mux.HandleFunc("/api/v1/edge/violation-attributions", s.workerAuthMiddleware(s.handleEdgeViolationAttribution))
	mux.HandleFunc("/api/v1/edge/dwell-episodes", s.workerAuthMiddleware(s.handleEdgeDwellEpisode))
	mux.HandleFunc("/api/v1/edge/person-registry", s.workerAuthMiddleware(s.handleEdgePersonRegistry))
	mux.HandleFunc("/api/v1/edge/track-designations", s.workerAuthMiddleware(s.handleEdgeTrackDesignations))
	mux.HandleFunc("/api/v1/edge/track-sightings", s.workerAuthMiddleware(s.handleEdgeTrackSighting))
	mux.HandleFunc("/api/v1/edge/unknown-alerts", s.workerAuthMiddleware(s.handleEdgeUnknownAlert))
	mux.HandleFunc("/api/v1/edge/role-rule-shadow", s.workerAuthMiddleware(s.handleEdgeRoleShadow))
	mux.HandleFunc("/api/v1/edge/zones-v2", s.workerAuthMiddleware(s.handleEdgeZonesV2))
	mux.HandleFunc("/api/v1/edge/heatmap", s.workerAuthMiddleware(s.handleEdgeHeatmap))
	mux.HandleFunc("/api/v1/edge/heartbeat", s.workerAuthMiddleware(s.handleEdgeHeartbeat))
}

func (s *Server) handleSiteSubRoutes(w http.ResponseWriter, r *http.Request) {
	// Path format: /api/v1/sites/{site_id}/...
	parts := strings.Split(strings.Trim(r.URL.Path, "/"), "/")
	if len(parts) >= 4 {
		siteID := parts[3]
		subResource := ""
		if len(parts) >= 5 {
			subResource = parts[4]
		}
		subSubResource := ""
		if len(parts) >= 6 {
			subSubResource = parts[5]
		}

		// Helper to wrap sub-routes with authentication and site-level tenant authorization
		withSiteAuth := func(next func(http.ResponseWriter, *http.Request)) http.HandlerFunc {
			return s.authMiddleware(func(w http.ResponseWriter, r *http.Request) {
				if !methodAllowedForSiteResource(subResource, subSubResource, r.Method) {
					w.Header().Set("Allow", "GET, HEAD")
					s.writeError(w, http.StatusMethodNotAllowed, "METHOD_NOT_ALLOWED", "This resource can only be read.", nil)
					return
				}
				if err := s.AuthorizeSiteAccess(r, siteID); err != nil {
					s.writeError(w, http.StatusForbidden, "FORBIDDEN", "You are not authorized for this site.", nil)
					return
				}
				if _, err := uuid.Parse(siteID); err != nil {
					s.writeError(w, http.StatusBadRequest, "INVALID_SITE_ID", "The site id is not valid.", nil)
					return
				}
				next(w, r)
			})
		}

		switch subResource {
		case "violations":
			if len(parts) >= 6 {
				violationID := subSubResource
				action := ""
				if len(parts) >= 7 {
					action = parts[6]
				}
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					s.handleSiteViolationAction(w, r, siteID, violationID, action)
				})(w, r)
				return
			}
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				q := r.URL.Query()
				q.Set("site_id", siteID)
				r.URL.RawQuery = q.Encode()
				s.handleViolations(w, r)
			})(w, r)
			return
		case "analytics":
			if subSubResource == "daily" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					q := r.URL.Query()
					q.Set("site_id", siteID)
					r.URL.RawQuery = q.Encode()
					s.handleAnalyticsDaily(w, r)
				})(w, r)
				return
			}
			if subSubResource == "dashboard" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					q := r.URL.Query()
					q.Set("site_id", siteID)
					r.URL.RawQuery = q.Encode()
					s.handleAnalyticsDashboard(w, r)
				})(w, r)
				return
			}
		case "persons":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handlePersonProfile(w, r)
			})(w, r)
			return
		case "person-registry":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleSitePersonRegistry(w, r, siteID, parts)
			})(w, r)
			return
		case "person-reports":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleSitePersonReports(w, r, siteID, parts)
			})(w, r)
			return
		case "person-tracking":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleSitePersonTracking(w, r, siteID, parts)
			})(w, r)
			return
		case "teaching":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleSiteTeaching(w, r, siteID, parts)
			})(w, r)
			return
		case "assistant":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleSiteAssistant(w, r, siteID, parts)
			})(w, r)
			return
		case "agent":
			if subSubResource == "query" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					s.handleAgentQuery(w, r, siteID)
				})(w, r)
				return
			}
		case "person-roles":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleSitePersonRoles(w, r, siteID, parts)
			})(w, r)
			return
		case "role-rules":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleSiteRoleRules(w, r, siteID, parts)
			})(w, r)
			return
		case "unknown-alerts":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleSiteUnknownAlerts(w, r, siteID, parts)
			})(w, r)
			return
		case "visits":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleSiteVisits(w, r, siteID, parts)
			})(w, r)
			return
		case "dashboard":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleSiteDashboardMetrics(w, r, siteID)
			})(w, r)
			return
		case "retention":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleRetention(w, r, siteID) })(w, r)
			return
		case "feedback":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleFeedbackAdmin(w, r, siteID, subSubResource) })(w, r)
			return
		case "shifts":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleShifts(w, r, siteID) })(w, r)
			return
		case "trends":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleTrends(w, r, siteID) })(w, r)
			return
		case "response-daily":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleResponseDaily(w, r, siteID) })(w, r)
			return
		case "zone-throughput":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleZoneThroughput(w, r, siteID) })(w, r)
			return
		case "camera-uptime":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleCameraUptime(w, r, siteID) })(w, r)
			return
		case "response-stats":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleResponseStats(w, r, siteID) })(w, r)
			return
		case "safety":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleSafety(w, r, siteID, parts[5:]) })(w, r)
			return
		case "gate-counts":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleGateCounts(w, r, siteID) })(w, r)
			return
		case "production":
			if subSubResource == "summary" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleProductionSummary(w, r, siteID) })(w, r)
				return
			}
		case "zones-v2":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleFloorZones(w, r, siteID, parts[5:]) })(w, r)
			return
		case "doors":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleFloorDoors(w, r, siteID, parts[5:]) })(w, r)
			return
		case "zone-activity":
			if subSubResource == "shifts" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleZoneShifts(w, r, siteID) })(w, r)
				return
			}
			if subSubResource == "hourly" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleZoneHourly(w, r, siteID) })(w, r)
				return
			}
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleZoneActivity(w, r, siteID) })(w, r)
			return
		case "ws-ticket":
			withSiteAuth(s.handleWSTicket)(w, r)
			return
		case "ws-events":
			s.wsHub.HandleSiteWS(w, r, siteID)
			return
		case "events":
			if subSubResource == "export" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					q := r.URL.Query()
					q.Set("site_id", siteID)
					r.URL.RawQuery = q.Encode()
					s.handleReportsExport(w, r)
				})(w, r)
				return
			}
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				q := r.URL.Query()
				q.Set("site_id", siteID)
				r.URL.RawQuery = q.Encode()
				s.handleEvents(w, r)
			})(w, r)
			return
		case "incidents":
			if len(parts) >= 7 {
				eventID := subSubResource
				action := parts[6]
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					s.handleIncidentAction(w, r, siteID, eventID, action)
				})(w, r)
				return
			}
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				q := r.URL.Query()
				q.Set("site_id", siteID)
				r.URL.RawQuery = q.Encode()
				s.handleEvents(w, r)
			})(w, r)
			return
		case "cameras":
			if len(parts) == 7 && parts[6] == "zone" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleCameraZone(w, r, siteID, subSubResource) })(w, r)
				return
			}
			if len(parts) == 7 && parts[6] == "gate-line" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleCameraGateLine(w, r, siteID, subSubResource) })(w, r)
				return
			}
			if len(parts) == 7 && parts[6] == "calibration" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleCameraCalibration(w, r, siteID, subSubResource) })(w, r)
				return
			}
			if len(parts) == 7 && parts[6] == "keep-clear" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleCameraKeepClear(w, r, siteID, subSubResource) })(w, r)
				return
			}
			if len(parts) == 7 && parts[6] == "heatmap" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleCameraHeatmap(w, r, siteID, subSubResource) })(w, r)
				return
			}
			if len(parts) == 7 && parts[6] == "detections" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleCameraDetections(w, r, siteID, subSubResource) })(w, r)
				return
			}
			if len(parts) == 7 && parts[6] == "inference" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleCameraInference(w, r, siteID, subSubResource) })(w, r)
				return
			}
			if subSubResource == "onvif-discover" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					s.handleCameraONVIFDiscover(w, r, siteID)
				})(w, r)
				return
			}
			if subSubResource == "test-connection" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					s.handleCameraTestConnection(w, r, siteID)
				})(w, r)
				return
			}
			if len(parts) == 6 && (r.Method == http.MethodPut || r.Method == http.MethodPatch || r.Method == http.MethodDelete) {
				cameraID := subSubResource
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					s.handleCameraItem(w, r, siteID, cameraID)
				})(w, r)
				return
			}
			if len(parts) >= 7 && parts[6] == "webrtc" {
				cameraID := subSubResource
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					s.handleCameraWebRTC(w, r, siteID, cameraID)
				})(w, r)
				return
			}
			if r.Method == http.MethodPost {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					s.handleRegisterSiteCamera(w, r, siteID)
				})(w, r)
				return
			}
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleGetSiteCameras(w, r, siteID)
			})(w, r)
			return
		case "worker-runtime":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleWorkerRuntime(w, r, siteID) })(w, r)
			return
		case "active-streams":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleSiteActiveStreams(w, r, siteID)
			})(w, r)
			return
		case "nvrs":
			if len(parts) == 6 && r.Method == http.MethodDelete {
				nvrID := subSubResource
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) { s.handleDeleteNVR(w, r, siteID, nvrID) })(w, r)
				return
			}
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleSiteNVRs(w, r, siteID)
			})(w, r)
			return
		case "employees":
			if subSubResource == "export" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					s.handleExportEmployees(w, r, siteID)
				})(w, r)
				return
			}
			if subSubResource == "import" {
				action := ""
				if len(parts) >= 7 {
					action = parts[6]
				}
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					s.handleSiteEmployeesImport(w, r, siteID, action)
				})(w, r)
				return
			}
			if subSubResource == "import-template" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					s.handleEmployeesImportTemplate(w, r, siteID)
				})(w, r)
				return
			}
			if len(parts) >= 6 && subSubResource != "" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					s.handleEmployeeProfile(w, r, siteID, parts)
				})(w, r)
				return
			}
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleSiteEmployees(w, r, siteID)
			})(w, r)
			return
		case "journeys":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleIncidents(w, r, siteID, parts)
			})(w, r)
			return
		case "identity-settings":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleIdentitySettings(w, r, siteID)
			})(w, r)
			return
		case "presence":
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				s.handleSitePresence(w, r, siteID)
			})(w, r)
			return
		case "alerts":
			// Supports both /sites/{id}/alerts and /sites/{id}/alerts/inbox
			if subSubResource == "inbox" || subSubResource == "" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					q := r.URL.Query()
					q.Set("site_id", siteID)
					r.URL.RawQuery = q.Encode()
					s.handleAlertsInbox(w, r)
				})(w, r)
				return
			}
			// Supports /sites/{id}/alerts/{event_id}/actions
			if len(parts) >= 7 && parts[6] == "actions" {
				withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
					q := r.URL.Query()
					q.Set("site_id", siteID)
					q.Set("event_id", subSubResource)
					r.URL.RawQuery = q.Encode()
					s.handleAlertAction(w, r)
				})(w, r)
				return
			}
		case "embeddings":
			// Biometric embeddings export strictly restricted to senior management
			withSiteAuth(func(w http.ResponseWriter, r *http.Request) {
				claims, _ := r.Context().Value("user_claims").(*UserClaims)
				if claims == nil || (claims.Role != "admin") {
					s.writeError(w, http.StatusForbidden, "FORBIDDEN", "biometric embedding export restricted to senior management", nil)
					return
				}
				s.handleSiteEmbeddings(w, r, siteID)
			})(w, r)
			return
		}
	}
	http.NotFound(w, r)
}

// readOnlySiteResources never change anything, so only GET and HEAD are served. Before this a
// DELETE or POST to one of them quietly ran the read handler and answered 200.
var readOnlySiteResources = map[string]bool{
	"analytics": true, "dashboard": true, "trends": true, "response-daily": true, "zone-throughput": true,
	"camera-uptime": true, "response-stats": true, "presence": true, "events": true, "production": true,
}

func methodAllowedForSiteResource(subResource, subSubResource, method string) bool {
	readOnly := readOnlySiteResources[subResource] || (subSubResource == "export" && (subResource == "events" || subResource == "employees"))
	if !readOnly {
		return true
	}
	return method == http.MethodGet || method == http.MethodHead
}
