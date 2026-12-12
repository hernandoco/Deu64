package main

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

// fakeStore: store en memoria para probar los endpoints sin PostgreSQL.
type fakeStore struct {
	profiles  map[string]*profile
	saveErr   error
	saved     *profileInput
	savedMail string
	countries []country
}

func (f *fakeStore) getProfile(_ context.Context, sub string) (*profile, error) {
	return f.profiles[sub], nil
}

func (f *fakeStore) saveProfile(_ context.Context, sub, email string, in profileInput) (*profile, error) {
	if f.saveErr != nil {
		return nil, f.saveErr
	}
	f.saved, f.savedMail = &in, email
	p := &profile{Email: email, FirstName: in.FirstName, LastName: in.LastName,
		CountryCode: in.CountryCode, UsageTime: in.UsageTime, TimeZone: in.TimeZone,
		Language: in.Language, TermsVersion: in.TermsVersion,
		TermsAcceptedAt: time.Now(), AdultConfirmedAt: time.Now()}
	if f.profiles == nil {
		f.profiles = map[string]*profile{}
	}
	f.profiles[sub] = p
	return p, nil
}

func (f *fakeStore) countryExists(_ context.Context, code string) (bool, error) {
	return code == "CO" || code == "DE", nil
}

func (f *fakeStore) listCountries(_ context.Context, lang string) ([]country, error) {
	return f.countries, nil
}

func validRequest() profileRequest {
	return profileRequest{
		FirstName: "  Ana ", LastName: "Pérez", CountryCode: "co", UsageTime: "20:00",
		TimeZone: "America/Bogota", Language: "es", AcceptsTerms: true,
		TermsVersion: currentTermsVersion, ConfirmsAdult: true,
	}
}

func TestValidateProfileAcceptsAndCleans(t *testing.T) {
	in, fields := validateProfile(validRequest())
	if len(fields) != 0 {
		t.Fatalf("errores: %v", fields)
	}
	if in.FirstName != "Ana" || in.CountryCode != "CO" {
		t.Errorf("no se limpiaron los datos: %+v", in)
	}
	// apellidos es opcional
	req := validRequest()
	req.LastName = ""
	if _, fields := validateProfile(req); len(fields) != 0 {
		t.Errorf("sin apellidos: %v", fields)
	}
}

func TestValidateProfileErrors(t *testing.T) {
	cases := []struct {
		name  string
		edit  func(*profileRequest)
		field string
		code  string
	}{
		{"sin nombre", func(r *profileRequest) { r.FirstName = "   " }, "firstName", "required"},
		{"nombre largo", func(r *profileRequest) { r.FirstName = strings.Repeat("á", 81) }, "firstName", "too_long"},
		{"apellidos largos", func(r *profileRequest) { r.LastName = strings.Repeat("a", 121) }, "lastName", "too_long"},
		{"sin país", func(r *profileRequest) { r.CountryCode = "" }, "countryCode", "required"},
		{"país mal escrito", func(r *profileRequest) { r.CountryCode = "COL" }, "countryCode", "invalid"},
		{"sin hora", func(r *profileRequest) { r.UsageTime = "" }, "usageTime", "required"},
		{"hora inválida", func(r *profileRequest) { r.UsageTime = "25:00" }, "usageTime", "invalid"},
		{"sin zona", func(r *profileRequest) { r.TimeZone = "" }, "timeZone", "required"},
		{"zona inválida", func(r *profileRequest) { r.TimeZone = "Marte/Olimpo" }, "timeZone", "invalid"},
		{"zona Local", func(r *profileRequest) { r.TimeZone = "Local" }, "timeZone", "invalid"},
		{"sin idioma", func(r *profileRequest) { r.Language = "" }, "language", "required"},
		{"idioma no soportado", func(r *profileRequest) { r.Language = "it" }, "language", "invalid"},
		{"no aceptó términos", func(r *profileRequest) { r.AcceptsTerms = false }, "acceptsTerms", "required"},
		{"términos viejos", func(r *profileRequest) { r.TermsVersion = "2020-01-v1" }, "termsVersion", "outdated"},
		{"no confirmó ser adulto", func(r *profileRequest) { r.ConfirmsAdult = false }, "confirmsAdult", "required"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			req := validRequest()
			c.edit(&req)
			_, fields := validateProfile(req)
			if fields[c.field] != c.code || len(fields) != 1 {
				t.Fatalf("esperaba %s=%s, obtuve %v", c.field, c.code, fields)
			}
		})
	}
}

// callProfile llama al endpoint ya autenticado como testSub.
func callProfile(st store, lookup emailLookup, method, body string) *httptest.ResponseRecorder {
	if lookup == nil {
		lookup = func(context.Context, authUser) (string, error) { return "ana@example.com", nil }
	}
	req := httptest.NewRequest(method, "/api/v1/perfil", strings.NewReader(body))
	rec := httptest.NewRecorder()
	profileHandler(st, lookup)(rec, req, authUser{Sub: testSub, AccessToken: "tok"})
	return rec
}

func jsonBody(t *testing.T, v any) string {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func TestGetProfile(t *testing.T) {
	st := &fakeStore{}
	if rec := callProfile(st, nil, http.MethodGet, ""); rec.Code != http.StatusNotFound {
		t.Fatalf("sin perfil: %d", rec.Code)
	}
	st.profiles = map[string]*profile{testSub: {FirstName: "Ana", Email: "ana@example.com"}}
	rec := callProfile(st, nil, http.MethodGet, "")
	if rec.Code != http.StatusOK || !strings.Contains(rec.Body.String(), `"firstName":"Ana"`) {
		t.Fatalf("con perfil: %d %s", rec.Code, rec.Body)
	}
}

func TestPutProfileSavesWithEmailFromCognito(t *testing.T) {
	st := &fakeStore{}
	rec := callProfile(st, nil, http.MethodPut, jsonBody(t, validRequest()))
	if rec.Code != http.StatusOK {
		t.Fatalf("código %d: %s", rec.Code, rec.Body)
	}
	if st.savedMail != "ana@example.com" || st.saved.FirstName != "Ana" || st.saved.CountryCode != "CO" {
		t.Errorf("guardado: %q %+v", st.savedMail, st.saved)
	}
}

func TestPutProfileIgnoresEmailInBody(t *testing.T) {
	st := &fakeStore{}
	body := strings.Replace(jsonBody(t, validRequest()), "{", `{"email":"otro@example.com",`, 1)
	callProfile(st, nil, http.MethodPut, body)
	if st.savedMail != "ana@example.com" {
		t.Fatalf("se usó el correo del cuerpo: %q", st.savedMail)
	}
}

func TestPutProfileValidationAndCountry(t *testing.T) {
	st := &fakeStore{}
	req := validRequest()
	req.CountryCode = "ZZ" // bien escrito pero no existe
	req.FirstName = ""
	rec := callProfile(st, nil, http.MethodPut, jsonBody(t, req))
	var got validationError
	_ = json.Unmarshal(rec.Body.Bytes(), &got)
	if rec.Code != http.StatusBadRequest || got.Fields["countryCode"] != "invalid" || got.Fields["firstName"] != "required" {
		t.Fatalf("%d %s", rec.Code, rec.Body)
	}
	if st.saved != nil {
		t.Error("se guardó un perfil inválido")
	}
	if rec := callProfile(st, nil, http.MethodPut, "{no es json"); rec.Code != http.StatusBadRequest {
		t.Errorf("JSON inválido: %d", rec.Code)
	}
}

func TestPutProfileErrors(t *testing.T) {
	body := jsonBody(t, validRequest())
	noEmail := func(context.Context, authUser) (string, error) { return "", errors.New("sin red") }
	if rec := callProfile(&fakeStore{}, noEmail, http.MethodPut, body); rec.Code != http.StatusBadGateway {
		t.Errorf("sin correo: %d", rec.Code)
	}
	for err, code := range map[error]int{
		errEmailInUse:         http.StatusConflict,
		errAccountInactive:    http.StatusForbidden,
		errInvalidCountry:     http.StatusBadRequest,
		errors.New("se cayó"): http.StatusInternalServerError,
	} {
		if rec := callProfile(&fakeStore{saveErr: err}, nil, http.MethodPut, body); rec.Code != code {
			t.Errorf("%v: %d, esperaba %d", err, rec.Code, code)
		}
	}
	if rec := callProfile(nil, nil, http.MethodGet, ""); rec.Code != http.StatusServiceUnavailable {
		t.Errorf("sin base: %d", rec.Code)
	}
	if rec := callProfile(&fakeStore{}, nil, http.MethodDelete, ""); rec.Code != http.StatusMethodNotAllowed {
		t.Errorf("DELETE: %d", rec.Code)
	}
}

func TestCountries(t *testing.T) {
	st := &fakeStore{countries: []country{{Code: "DE", Name: "Deutschland"}}}
	call := func(query string) countriesResponse {
		rec := httptest.NewRecorder()
		countriesHandler(st)(rec, httptest.NewRequest(http.MethodGet, "/api/v1/paises"+query, nil))
		if rec.Code != http.StatusOK {
			t.Fatalf("%s: %d", query, rec.Code)
		}
		var r countriesResponse
		_ = json.Unmarshal(rec.Body.Bytes(), &r)
		return r
	}
	if r := call("?lang=de"); r.Language != "de" || r.Countries[0].Name != "Deutschland" {
		t.Errorf("de: %+v", r)
	}
	if r := call("?lang=it"); r.Language != "es" {
		t.Errorf("idioma no soportado debía usar es: %+v", r)
	}
}
