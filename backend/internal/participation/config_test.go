package participation

import (
	"bytes"
	"testing"
)

func TestInviteOrigin(t *testing.T) {
	parse := func(origin, env string) (Config, error) {
		return ParseConfig(func(k string) string {
			return map[string]string{"INVITE_PUBLIC_ORIGIN": origin, "FLOW_ENV": env}[k]
		}, bytes.Repeat([]byte{1}, 32))
	}
	for _, v := range [][2]string{{"", "production"}, {"https://convite.example", "production"}, {"https://convite.example/", "production"}, {"http://localhost:8080", "development"}} {
		if c, err := parse(v[0], v[1]); err != nil || c.InviteOrigin != "" && c.InviteOrigin[len(c.InviteOrigin)-1] == '/' {
			t.Fatal(v, err)
		}
	}
	for _, v := range [][2]string{{"http://convite.example", "production"}, {"convite.example", "development"}, {"https://a.example/x", "production"}, {"https://u:p@a.example", "production"}, {"https://a.example?x=1", "production"}, {"javascript:alert(1)", "development"}} {
		if _, err := parse(v[0], v[1]); err == nil {
			t.Fatal("accepted", v)
		}
	}
}
