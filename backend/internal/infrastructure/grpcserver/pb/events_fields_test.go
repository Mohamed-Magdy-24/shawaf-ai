package pb

import (
	"testing"

	"google.golang.org/protobuf/proto"
)

// The face-match lead travels in its own fields, and the older bboxes and subject_status numbers are unchanged.
func TestSubmitEventLeadFieldsRoundTrip(t *testing.T) {
	in := &SubmitEventRequest{SubjectStatus: "UNKNOWN_PERSON", EmployeeId: "EMP7", IdentityScore: 0.62,
		Bboxes: []*BoundingBox{{X1: .1, Y1: .2, X2: .3, Y2: .4, TrackId: 9}}}
	raw, err := proto.Marshal(in)
	if err != nil {
		t.Fatal(err)
	}
	var out SubmitEventRequest
	if err := proto.Unmarshal(raw, &out); err != nil {
		t.Fatal(err)
	}
	if out.GetEmployeeId() != "EMP7" || out.GetIdentityScore() != 0.62 || out.GetSubjectStatus() != "UNKNOWN_PERSON" || len(out.GetBboxes()) != 1 {
		t.Fatalf("round trip lost data: %+v", &out)
	}
	if f := in.ProtoReflect().Descriptor().Fields().ByName("subject_status"); f.Number() != 17 {
		t.Fatalf("subject_status must stay field 17, got %d", f.Number())
	}
}
