package httpapi

import (
	"context"
	"fmt"
	"sync"
	"time"
)

type sessionLimits struct {
	mu             sync.Mutex
	total          int
	users, cameras map[string]int
}

var liveSessions = sessionLimits{users: map[string]int{}, cameras: map[string]int{}}

func (l *sessionLimits) acquire(user, camera string) (func(), error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.total >= 32 || l.users[user] >= 4 || l.cameras[camera] >= 8 {
		return nil, fmt.Errorf("live session capacity reached")
	}
	l.total++
	l.users[user]++
	l.cameras[camera]++
	var once sync.Once
	return func() {
		once.Do(func() {
			l.mu.Lock()
			defer l.mu.Unlock()
			l.total--
			l.users[user]--
			l.cameras[camera]--
			if l.users[user] == 0 {
				delete(l.users, user)
			}
			if l.cameras[camera] == 0 {
				delete(l.cameras, camera)
			}
		})
	}, nil
}

var negotiateLimiter = NewRateLimiter(1, 4)

func (s *Server) liveSessionValid(claims *UserClaims, site string) bool {
	if claims.ExpiresAt == nil || claims.ExpiresAt.Time.Before(time.Now()) || s.db == nil {
		return false
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	var ok bool
	e := s.db.QueryRowContext(ctx, `SELECT NOT disabled AND credential_version=$2 AND role IN ('admin','operator') AND (role='admin' OR $3=ANY(allowed_sites)) AND NOT EXISTS(SELECT 1 FROM revoked_tokens WHERE token_id=$4) FROM operators WHERE id=$1`, claims.UserID, claims.CredentialVersion, site, claims.ID).Scan(&ok)
	return e == nil && ok
}
