package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"github.com/industrial-ai/surveillance/backend/internal/application/accounts"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/config"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/postgres"
	"io"
	"os"
	"time"
)

func resetAdmin() int {
	var in struct {
		Username string `json:"username"`
		Password string `json:"password"`
	}
	if json.NewDecoder(io.LimitReader(os.Stdin, 4096)).Decode(&in) != nil {
		fmt.Fprintln(os.Stderr, "Invalid local input.")
		return 1
	}
	cfg, e := config.Load()
	if e != nil {
		fmt.Fprintln(os.Stderr, "Local database configuration is unavailable.")
		return 1
	}
	db, e := sql.Open("postgres", cfg.DatabaseURL)
	if e != nil {
		return 1
	}
	defer db.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	if e = accounts.ResetAdminByUsername(ctx, postgres.NewPostgresRepo(db), in.Username, in.Password); e != nil {
		fmt.Fprintln(os.Stderr, e)
		return 1
	}
	fmt.Println("Admin password changed. All earlier sessions for that admin are now invalid. Sign in with the new password.")
	return 0
}
