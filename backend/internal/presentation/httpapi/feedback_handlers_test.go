package httpapi

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/industrial-ai/surveillance/backend/internal/domain/ports"
)

func TestEffectiveFeedback(t *testing.T) {
	if v := effectiveFeedback(ports.ViolationFeedback{}, false, "NEW"); v.Verdict != "" {
		t.Errorf("an untouched alarm has no verdict, got %q", v.Verdict)
	}
	if v := effectiveFeedback(ports.ViolationFeedback{}, false, "RESOLVED"); v.Verdict != "" {
		t.Errorf("resolving an alarm is not a verdict, got %q", v.Verdict)
	}
	v := effectiveFeedback(ports.ViolationFeedback{}, false, "FALSE_POSITIVE")
	if v.Verdict != ports.FeedbackWrong || v.Source != ports.FeedbackFromDismiss {
		t.Errorf("a dismissed alarm counts as wrong, got %+v", v)
	}
	v = effectiveFeedback(ports.ViolationFeedback{Verdict: ports.FeedbackCorrect}, true, "FALSE_POSITIVE")
	if v.Verdict != ports.FeedbackCorrect || v.Source != ports.FeedbackFromOperator {
		t.Errorf("an explicit verdict wins over the dismissal, got %+v", v)
	}
}

func TestCleanFrameFileStaysInsideTenantFolder(t *testing.T) {
	dir := t.TempDir()
	site := filepath.Join(dir, "site1")
	if err := os.MkdirAll(site, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(site, "a"+ports.CleanFrameSuffix), []byte("jpg"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "secret"+ports.CleanFrameSuffix), []byte("x"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(dir, "secret"+ports.CleanFrameSuffix), filepath.Join(site, "link"+ports.CleanFrameSuffix)); err != nil {
		t.Fatal(err)
	}
	root, _ := filepath.EvalSymlinks(site)
	s := &Server{evidenceDir: dir}
	if full, size := s.cleanFrameFile(root, "site1/a.jpg"); full == "" || size != 3 {
		t.Errorf("the clean frame should resolve, got %q %d", full, size)
	}
	for _, bad := range []string{"site1/missing.jpg", "site1/link.jpg", "../secret.jpg", "/etc/passwd", ""} {
		if full, _ := s.cleanFrameFile(root, bad); full != "" {
			t.Errorf("%q must not resolve, got %q", bad, full)
		}
	}
}
