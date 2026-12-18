// Package textnorm canonicalizes human-entered identifiers (account names,
// person names, departments) before storage and comparison. Without NFC, the
// same visible name typed with decomposed accents (e + combining acute) and
// precomposed (é) are different byte strings: duplicate accounts/persons and
// failed lookups. NFC plus trim is the canonical form; case folding for
// uniqueness stays with the existing EqualFold/ToLower checks.
//
// Wired at write time: person registry business id + full name (create,
// enroll-from-violation, update), employee full name + department (create,
// edit, JSON/CSV import), and zonerule.Normalize (zone name, label, allowed
// departments) — so an employee department and a zone's allowed department
// typed in different Unicode forms still compare equal. Account usernames
// need no wiring: accounts.ValidUsername admits ASCII only, so NFC is the
// identity there. Existing rows written before this are not rewritten;
// a decomposed legacy name stays decomposed until its next edit.
package textnorm

import (
	"strings"

	"golang.org/x/text/unicode/norm"
)

// NFC returns s trimmed and in Unicode NFC form.
func NFC(s string) string {
	return norm.NFC.String(strings.TrimSpace(s))
}

// Key is the comparison form: NFC, trimmed, case-folded.
func Key(s string) string {
	return strings.ToLower(NFC(s))
}
