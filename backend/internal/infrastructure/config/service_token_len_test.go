package config

import "testing"

func TestServiceTokenMustBeLongEnough(t *testing.T) {
	short := &Config{EdgeServiceToken: "abc123"}
	if short.ValidateServiceToken() == nil {
		t.Fatal("a 6 character service token must be refused at startup")
	}
	ok := &Config{EdgeServiceToken: "0123456789abcdef0123456789abcdef"}
	if err := ok.ValidateServiceToken(); err != nil {
		t.Fatalf("32 character token must be accepted: %v", err)
	}
}
