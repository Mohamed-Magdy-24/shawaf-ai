package httpapi

import (
	"github.com/industrial-ai/surveillance/backend/internal/application/accounts"
	"github.com/industrial-ai/surveillance/backend/internal/infrastructure/crypto"
)

func init() { accounts.Hasher = crypto.HashPassword }
