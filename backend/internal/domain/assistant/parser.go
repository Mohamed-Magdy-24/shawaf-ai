// Package assistant turns an operator's plain-language message (English or
// Egyptian Arabic) into one typed, inspectable intent. It is deliberately
// deterministic: no model, no network, no guessing. A message it cannot
// map with confidence becomes IntentClarify with the exact questions that
// would resolve it, so the chat can never hallucinate an answer or an
// action. Read intents are answered from live stores by the handler;
// write intents only ever produce a proposal the operator must confirm.
package assistant

import (
	"regexp"
	"strconv"
	"strings"
	"unicode"
)

type Intent string

const (
	IntentHelp            Intent = "help"
	IntentViolationsCount Intent = "violations.count"
	IntentViolationsList  Intent = "violations.list"
	IntentProductionCount Intent = "production.count"
	IntentZonesList       Intent = "zones.list"
	IntentRolesList       Intent = "roles.list"
	IntentLearningStatus  Intent = "learning.status"
	IntentTeachingStatus  Intent = "teaching.status"
	IntentCreateClass     Intent = "teaching.create_class"
	IntentAssignClass     Intent = "teaching.assign_class"
	IntentRequestRetrain  Intent = "learning.request_retrain"
	IntentClarify         Intent = "clarify"
)

// Command is the parsed intent plus its slots. Days is the look-back
// window in whole days (1 = today). Subject carries a violation type, a
// production metric, or a class name depending on the intent. Target
// carries a zone name for assignments. Action is watch/count/violation.
type Command struct {
	Intent     Intent
	Subject    string
	Target     string
	Action     string
	Days       int
	Yesterday  bool // window is yesterday only, not today
	Definition string
	// Clarify lists what is missing when Intent is IntentClarify.
	Clarify []string
	// Original is the operator's message, kept for audit/display only.
	Original string
}

// Catalog names the handler resolved for this site, so "assign carton to
// warehouse" can match real zones/classes (including operator synonyms)
// instead of inventing them. Matching is exact after normalization, or a
// whole-token containment; ambiguity clarifies, never picks.
type Catalog struct {
	Zones   []string
	Classes []string // display names and synonyms
}

var (
	// "teach/create/add a class called X", "علّم النظام كلاس اسمه X",
	// "ضيف حاجة جديدة اسمها X"
	createClassRe = regexp.MustCompile(`(?i)(?:teach|create|add|define)\s+(?:a\s+)?(?:new\s+)?(?:class|thing|object)?\s*(?:called|named)?\s*["']?([^"':,]+?)["']?(?:\s*(?::|means|is)\s+(.+))?$`)
	assignRe      = regexp.MustCompile(`(?i)(?:assign|watch|count|flag)\s+(.+?)\s+(?:in|at|on|to)\s+(?:zone\s+)?(.+)$`)
	daysRe        = regexp.MustCompile(`(?i)(?:last|past|آخر|اخر)\s+(\d{1,3})\s*(?:days?|يوم|أيام|ايام)`)
)

// violationTypes maps operator words (EN + AR) to stored type fragments.
// Matching against stored types is substring-based in the handler, so a
// fragment like "mask" covers NO_MASK / ppe_mask_missing alike.
var violationTypes = []struct{ words, fragment string }{
	{"mask كمامة الكمامة ماسك", "mask"},
	{"hairnet hair net هيرنت شبكة الشعر غطاء الشعر", "hairnet"},
	{"smoking smoke تدخين سيجارة سجاير", "smok"},
	{"intrusion intruder entry دخول منطقة ممنوعة اقتحام", "intru"},
	{"ppe معدات الوقاية", "ppe"},
	{"dwell bathroom حمام تأخير", "dwell"},
	{"unknown غريب مجهول شخص غريب", "unknown"},
}

var productionMetrics = []struct{ words, metric string }{
	{"carton cartons كرتونة كراتين كرتون", "cartons_sealed"},
	{"bag bags كيس أكياس اكياس", "bags"},
	{"raw cake cakes كيك خام عجينة", "raw_cakes"},
	{"reject rejects waste هالك تالف رفض", "rejects"},
}

func normalize(s string) string {
	s = strings.ToLower(strings.TrimSpace(s))
	// Strip Arabic diacritics/tatweel and unify letter forms operators mix.
	replacer := strings.NewReplacer("إ", "ا", "أ", "ا", "آ", "ا", "ة", "ه", "ى", "ي", "ـ", "")
	s = replacer.Replace(s)
	var b strings.Builder
	for _, r := range s {
		if unicode.Is(unicode.Mn, r) {
			continue
		}
		if unicode.IsPunct(r) && r != '_' && r != '-' {
			b.WriteRune(' ')
			continue
		}
		b.WriteRune(r)
	}
	return strings.Join(strings.Fields(b.String()), " ")
}

func hasAny(norm string, phrases ...string) bool {
	padded := " " + norm + " "
	for _, p := range phrases {
		if strings.Contains(padded, " "+normalize(p)+" ") || strings.Contains(norm, normalize(p)) {
			return true
		}
	}
	return false
}

func windowDays(norm string) int {
	if m := daysRe.FindStringSubmatch(norm); m != nil {
		if n, err := strconv.Atoi(m[1]); err == nil && n >= 1 && n <= 90 {
			return n
		}
	}
	switch {
	case hasAny(norm, "yesterday", "امبارح", "أمس"):
		return 1
	case hasAny(norm, "this week", "last week", "الاسبوع", "الأسبوع"):
		return 7
	case hasAny(norm, "this month", "last month", "الشهر"):
		return 30
	default:
		return 1
	}
}

// matchCatalog returns the single catalog entry named in norm, "" when
// none, and ambiguous=true when more than one distinct entry matches.
func matchCatalog(norm string, entries []string) (string, bool) {
	found := ""
	for _, e := range entries {
		ne := normalize(e)
		if ne == "" || !strings.Contains(" "+norm+" ", " "+ne+" ") && !strings.Contains(norm, ne) {
			continue
		}
		if found != "" && normalize(found) != ne {
			return "", true
		}
		found = e
	}
	return found, false
}

// Parse maps one message to a Command. It never returns an error: an
// unmappable message is a clarification, which is a valid answer.
func Parse(message string, cat Catalog) Command {
	original := strings.TrimSpace(message)
	norm := normalize(message)
	cmd := Command{Days: windowDays(norm), Yesterday: hasAny(norm, "yesterday", "امبارح", "أمس"), Original: original}
	if norm == "" {
		cmd.Intent = IntentClarify
		cmd.Clarify = []string{"Ask about violations, production counts, zones, roles, model learning, or teaching a new class."}
		return cmd
	}

	// Write intents first: they contain read keywords ("watch cartons").
	if hasAny(norm, "retrain", "train the model", "start training", "درب الموديل", "ابدأ التدريب", "ابدا التدريب", "اعمل تدريب") {
		cmd.Intent = IntentRequestRetrain
		return cmd
	}
	if m := createClassRe.FindStringSubmatch(original); m != nil &&
		hasAny(norm, "teach", "create", "add", "define", "علم", "علّم", "ضيف", "اضف", "أضف") {
		name := strings.TrimSpace(m[1])
		// The English regex also fires on "add zone X"; a class name must
		// not be a bare navigation noun.
		if name != "" && !hasAny(normalize(name), "zone", "camera", "user", "role") {
			cmd.Intent = IntentCreateClass
			cmd.Subject = name
			cmd.Definition = strings.TrimSpace(m[2])
			return cmd
		}
	}
	if hasAny(norm, "علم", "ضيف كلاس", "اضف كلاس", "حاجه جديده اسمها", "حاجة جديدة اسمها") {
		// Arabic create: name follows اسمها/اسمه/اسم.
		for _, marker := range []string{"اسمها", "اسمه", "اسم"} {
			if i := strings.Index(original, marker); i >= 0 {
				name := strings.TrimSpace(original[i+len(marker):])
				if j := strings.IndexAny(name, ":："); j >= 0 {
					cmd.Definition = strings.TrimSpace(name[j+1:])
					name = strings.TrimSpace(name[:j])
				}
				if name != "" {
					cmd.Intent = IntentCreateClass
					cmd.Subject = name
					return cmd
				}
			}
		}
	}
	if m := assignRe.FindStringSubmatch(original); m != nil {
		zone, ambiguous := matchCatalog(norm, cat.Zones)
		class, classAmbiguous := matchCatalog(norm, cat.Classes)
		if ambiguous || classAmbiguous {
			cmd.Intent = IntentClarify
			cmd.Clarify = []string{"More than one zone or class matches that name. Use the exact name from the Zones or Teaching page."}
			return cmd
		}
		if zone != "" && class != "" {
			cmd.Intent = IntentAssignClass
			cmd.Subject = class
			cmd.Target = zone
			cmd.Action = "watch"
			switch {
			case hasAny(norm, "count", "عد", "احسب"):
				cmd.Action = "count"
			case hasAny(norm, "flag", "violation", "مخالفة", "مخالفه"):
				cmd.Action = "violation"
			}
			return cmd
		}
		if hasAny(norm, "assign") {
			cmd.Intent = IntentClarify
			cmd.Clarify = []string{"Name an existing taught class and an existing zone, for example: assign damaged carton to warehouse."}
			return cmd
		}
	}

	switch {
	case hasAny(norm, "help", "what can you do", "مساعدة", "مساعده", "تقدر تعمل ايه", "بتعمل ايه"):
		cmd.Intent = IntentHelp
	case hasAny(norm, "learning", "model status", "review queue", "الموديل", "التعليم", "المراجعة", "المراجعه"):
		cmd.Intent = IntentLearningStatus
	case hasAny(norm, "teaching", "taught", "classes", "readiness", "الكلاسات", "التدريس", "جاهزية", "جاهزيه"):
		cmd.Intent = IntentTeachingStatus
	case hasAny(norm, "zones", "zone list", "المناطق", "الزونات"):
		cmd.Intent = IntentZonesList
	case hasAny(norm, "roles", "role list", "الأدوار", "الادوار", "الرولات"):
		cmd.Intent = IntentRolesList
	case isProduction(norm):
		cmd.Intent = IntentProductionCount
		for _, pm := range productionMetrics {
			if hasAny(norm, strings.Fields(pm.words)...) {
				cmd.Subject = pm.metric
				break
			}
		}
	case isViolations(norm):
		if hasAny(norm, "show", "list", "latest", "recent", "اعرض", "وريني", "اخر", "آخر") &&
			!hasAny(norm, "how many", "count", "كام", "عدد") {
			cmd.Intent = IntentViolationsList
		} else {
			cmd.Intent = IntentViolationsCount
		}
		for _, vt := range violationTypes {
			if hasAny(norm, strings.Fields(vt.words)...) {
				cmd.Subject = vt.fragment
				break
			}
		}
	default:
		cmd.Intent = IntentClarify
		cmd.Clarify = []string{
			"I answer from live data only. Try: \"how many mask violations today\", \"cartons this week\", \"list zones\", \"model status\", or \"teach a class called damaged pallet\".",
		}
	}
	return cmd
}

func isProduction(norm string) bool {
	return hasAny(norm, "production", "produced", "carton", "cartons", "bags", "raw cakes", "rejects",
		"انتاج", "إنتاج", "كراتين", "كرتونة", "أكياس", "هالك")
}

func isViolations(norm string) bool {
	return hasAny(norm, "violation", "violations", "mask", "hairnet", "smoking", "intrusion",
		"مخالفة", "مخالفات", "مخالفه", "كمامة", "هيرنت", "تدخين", "غريب")
}
