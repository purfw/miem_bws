package pgx

import "testing"

func TestPoolSize(t *testing.T) {
	for _, test := range []struct {
		env      string
		fallback int32
		want     int32
	}{
		{"", 20, 20},
		{"", 0, 15},
		{"8", 20, 8},
		{"0", 20, 20},
		{"-1", 20, 20},
		{"many", 20, 20},
	} {
		t.Setenv("DB_MAX_CONNS", test.env)
		if got := poolSize(test.fallback); got != test.want {
			t.Errorf("DB_MAX_CONNS=%q fallback=%d: got %d, want %d", test.env, test.fallback, got, test.want)
		}
	}
}
