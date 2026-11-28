package httpapi

import (
	"context"
	"fmt"
	"sync"
	"time"
)

// Live video session caps (backpressure for the shared go2rtc and the PC's network).
const (
	maxLiveSessions          = 32
	maxLiveSessionsPerUser   = 4
	maxLiveSessionsPerCamera = 8
)

type sessionLimits struct {
	mu             sync.Mutex
	total          int
	users, cameras map[string]int
	// ends lists, oldest first, how to end each open session of one user on one camera.
	ends map[string][]*liveEnd
}

type liveEnd struct{ end func() }

// maxLiveSessionsPerUserCamera: one person re-opening a camera (refresh, overlay switch) replaces
// their own oldest stream instead of waiting for it to time out and hitting the cap.
const maxLiveSessionsPerUserCamera = 2

var liveSessions = sessionLimits{users: map[string]int{}, cameras: map[string]int{}, ends: map[string][]*liveEnd{}}

// replaceOldest ends this user's oldest sessions on the camera so at most one stays before a new one opens.
func (l *sessionLimits) replaceOldest(user, camera string) {
	key := user + "|" + camera
	l.mu.Lock()
	var stop []*liveEnd
	for len(l.ends[key]) >= maxLiveSessionsPerUserCamera {
		stop = append(stop, l.ends[key][0])
		l.ends[key] = l.ends[key][1:]
	}
	l.mu.Unlock()
	for _, e := range stop {
		e.end()
	}
}

// track remembers how to end a session; the returned func forgets it.
func (l *sessionLimits) track(user, camera string, end func()) func() {
	key := user + "|" + camera
	e := &liveEnd{end: end}
	l.mu.Lock()
	l.ends[key] = append(l.ends[key], e)
	l.mu.Unlock()
	return func() {
		l.mu.Lock()
		defer l.mu.Unlock()
		list := l.ends[key]
		for i, x := range list {
			if x == e {
				l.ends[key] = append(list[:i:i], list[i+1:]...)
				break
			}
		}
		if len(l.ends[key]) == 0 {
			delete(l.ends, key)
		}
	}
}

func (l *sessionLimits) acquire(user, camera string) (func(), error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.total >= maxLiveSessions || l.users[user] >= maxLiveSessionsPerUser || l.cameras[camera] >= maxLiveSessionsPerCamera {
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
	if claims.ExpiresAt == nil || claims.ExpiresAt.Time.Before(time.Now()) || s.sessions == nil {
		return false
	}
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	return s.sessions.SessionStillValid(ctx, claims.UserID, claims.CredentialVersion, site, claims.ID)
}
