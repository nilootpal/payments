package config_test

import (
	"strings"
	"testing"
	"time"

	"github.com/nilootpal/payments/internal/platform/config"
)

func TestEnvReportsEveryProblem(t *testing.T) {
	vars := map[string]string{
		"PORT": "eighty",
		"MODE": "fast",
		"NAME": "   ",
	}

	env := config.New(func(key string) (string, bool) {
		val, ok := vars[key]
		return val, ok
	})

	port := env.Int("PORT", 8080)
	env.OneOf("MODE", "safe", "safe", "strict")
	env.Required("NAME")
	timeout := env.Duration("TIMEOUT", 5*time.Second)

	if port != 8080 || timeout != 5*time.Second {
		t.Errorf("got port %d, timeout %v; want 8080, 5s", port, timeout)
	}

	err := env.Err()
	if err == nil {
		t.Fatalf("want an error, got nil")
	}
	for _, key := range []string{"PORT", "MODE", "NAME"} {
		if !strings.Contains(err.Error(), key+":") {
			t.Errorf("error doesn't mention %s: \n%v", key, err)
		}
	}
}
