package main

import (
	"crypto/rand"
	"crypto/rsa"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"
)

// Claves y tokens de prueba: el verificador usa la clave pública de prueba
// en lugar de las de Cognito.
var testKey = func() *rsa.PrivateKey {
	k, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		panic(err)
	}
	return k
}()

const testSub = "11111111-2222-4333-8444-555555555555"

func testVerifier() *tokenVerifier {
	return &tokenVerifier{
		keyfunc:  func(*jwt.Token) (any, error) { return &testKey.PublicKey, nil },
		issuer:   "https://cognito-idp.test/pool",
		clientID: "app-de-prueba",
	}
}

// accessToken firma un access token válido; edit permite estropearlo.
func accessToken(t *testing.T, edit func(c jwt.MapClaims)) string {
	t.Helper()
	c := jwt.MapClaims{
		"sub":       testSub,
		"iss":       "https://cognito-idp.test/pool",
		"token_use": "access",
		"client_id": "app-de-prueba",
		"scope":     "openid email",
		"exp":       time.Now().Add(time.Hour).Unix(),
	}
	if edit != nil {
		edit(c)
	}
	s, err := jwt.NewWithClaims(jwt.SigningMethodRS256, c).SignedString(testKey)
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func TestVerifyAcceptsValidAccessToken(t *testing.T) {
	sub, err := testVerifier().verify(accessToken(t, nil))
	if err != nil || sub != testSub {
		t.Fatalf("sub=%q err=%v", sub, err)
	}
}

func TestVerifyRejectsBadTokens(t *testing.T) {
	otherKey, _ := rsa.GenerateKey(rand.Reader, 2048)
	signedByOther, _ := jwt.NewWithClaims(jwt.SigningMethodRS256, jwt.MapClaims{
		"sub": testSub, "iss": "https://cognito-idp.test/pool", "token_use": "access",
		"client_id": "app-de-prueba", "exp": time.Now().Add(time.Hour).Unix(),
	}).SignedString(otherKey)
	hs256, _ := jwt.NewWithClaims(jwt.SigningMethodHS256, jwt.MapClaims{
		"sub": testSub, "iss": "https://cognito-idp.test/pool", "token_use": "access",
		"client_id": "app-de-prueba", "exp": time.Now().Add(time.Hour).Unix(),
	}).SignedString([]byte("secreto"))

	cases := map[string]string{
		"vencido":          accessToken(t, func(c jwt.MapClaims) { c["exp"] = time.Now().Add(-time.Hour).Unix() }),
		"sin vencimiento":  accessToken(t, func(c jwt.MapClaims) { delete(c, "exp") }),
		"otro emisor":      accessToken(t, func(c jwt.MapClaims) { c["iss"] = "https://otro" }),
		"es un ID token":   accessToken(t, func(c jwt.MapClaims) { c["token_use"] = "id" }),
		"de otra app":      accessToken(t, func(c jwt.MapClaims) { c["client_id"] = "otra-app" }),
		"sin sub":          accessToken(t, func(c jwt.MapClaims) { delete(c, "sub") }),
		"firmado con otra": signedByOther,
		"algoritmo HS256":  hs256,
		"basura":           "esto.no.es-un-jwt",
	}
	for name, tok := range cases {
		t.Run(name, func(t *testing.T) {
			if _, err := testVerifier().verify(tok); err == nil {
				t.Fatal("se aceptó un token inválido")
			}
		})
	}
}

func TestWithAuth(t *testing.T) {
	var got authUser
	h := withAuth(testVerifier(), func(w http.ResponseWriter, r *http.Request, u authUser) {
		got = u
		w.WriteHeader(http.StatusNoContent)
	})
	call := func(header string) int {
		req := httptest.NewRequest(http.MethodGet, "/api/v1/perfil", nil)
		if header != "" {
			req.Header.Set("Authorization", header)
		}
		rec := httptest.NewRecorder()
		h(rec, req)
		return rec.Code
	}

	if c := call(""); c != http.StatusUnauthorized {
		t.Errorf("sin token: %d", c)
	}
	if c := call("Basic abc"); c != http.StatusUnauthorized {
		t.Errorf("otro esquema: %d", c)
	}
	if c := call("Bearer " + accessToken(t, func(c jwt.MapClaims) { c["token_use"] = "id" })); c != http.StatusUnauthorized {
		t.Errorf("ID token: %d", c)
	}
	tok := accessToken(t, nil)
	if c := call("Bearer " + tok); c != http.StatusNoContent {
		t.Fatalf("token válido: %d", c)
	}
	if got.Sub != testSub || got.AccessToken != tok {
		t.Errorf("usuario: %+v", got)
	}
}

func TestWithAuthWithoutVerifierIs503(t *testing.T) {
	h := withAuth(nil, func(http.ResponseWriter, *http.Request, authUser) { t.Fatal("no debía pasar") })
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "/api/v1/perfil", nil)
	req.Header.Set("Authorization", "Bearer x")
	h(rec, req)
	if rec.Code != http.StatusServiceUnavailable {
		t.Fatalf("código %d", rec.Code)
	}
}

func TestCognitoUserInfoEmail(t *testing.T) {
	var body string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/oauth2/userInfo" || r.Header.Get("Authorization") != "Bearer tok" {
			w.WriteHeader(http.StatusUnauthorized)
			return
		}
		w.Write([]byte(body))
	}))
	defer srv.Close()
	old := cognitoDomain
	cognitoDomain = srv.URL
	defer func() { cognitoDomain = old }()
	lookup := cognitoUserInfoEmail(srv.Client())
	u := authUser{Sub: testSub, AccessToken: "tok"}

	body = `{"sub":"` + testSub + `","email":"ana@example.com","email_verified":"true"}`
	if email, err := lookup(t.Context(), u); err != nil || email != "ana@example.com" {
		t.Fatalf("email=%q err=%v", email, err)
	}
	for name, b := range map[string]string{
		"otro usuario":       `{"sub":"otro","email":"ana@example.com","email_verified":"true"}`,
		"sin correo":         `{"sub":"` + testSub + `","email_verified":"true"}`,
		"correo sin validar": `{"sub":"` + testSub + `","email":"ana@example.com","email_verified":"false"}`,
	} {
		body = b
		if _, err := lookup(t.Context(), u); err == nil {
			t.Errorf("%s: se aceptó", name)
		}
	}
	if _, err := lookup(t.Context(), authUser{Sub: testSub, AccessToken: "malo"}); err == nil {
		t.Error("401 de userInfo: se aceptó")
	}
}
