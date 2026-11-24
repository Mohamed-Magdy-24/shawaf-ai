package httpapi

import (
	"strings"
	"time"
)

// spreadsheetSafe neutralises CSV/XLSX formula injection. A cell that starts with =, +, -, @,
// tab or carriage return is evaluated as a formula by Excel and LibreOffice, so a camera name,
// note or person name typed by one user could run on the machine of whoever opens the export.
// A leading apostrophe makes the spreadsheet treat the value as plain text.
func spreadsheetSafe(v string) string {
	if v == "" {
		return v
	}
	switch v[0] {
	case '=', '+', '-', '@', '\t', '\r':
		return "'" + v
	}
	return v
}

func spreadsheetSafeRow(cols []string) []string {
	out := make([]string, len(cols))
	for i, c := range cols {
		out[i] = spreadsheetSafe(c)
	}
	return out
}

const (
	maxAnalyticsRange = 366 * 24 * time.Hour
	maxNoteLen        = 1000
)

// parseExportTime accepts RFC 3339 or a plain date.
func parseExportTime(s string) (time.Time, bool) {
	s = strings.TrimSpace(s)
	if t, err := time.Parse(time.RFC3339, s); err == nil {
		return t.UTC(), true
	}
	if t, err := time.Parse("2006-01-02", s); err == nil {
		return t.UTC(), true
	}
	return time.Time{}, false
}

func validExportTimes(values ...string) bool {
	for _, v := range values {
		if _, ok := parseExportTime(v); !ok {
			return false
		}
	}
	return true
}
