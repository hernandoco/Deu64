package main

/*
	 ----------------------------------------------------------------------
			Perfil del usuario y lista de países (12-dic-2026)
	   ----------------------------------------------------------------------
	GET  /api/v1/perfil         200 perfil | 404 aún no completó el registro
	PUT  /api/v1/perfil         crea o actualiza el perfil (formulario)
	GET  /api/v1/paises?lang=xx países en el idioma pedido (sin login)

	/perfil exige "Authorization: Bearer <access token de Cognito>". El
	usuario (sub) y el correo salen del token, nunca del cuerpo de la
	petición. No se pide teléfono ni datos de los niños.
*/

import (
	"context"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"
)

// Versión vigente de los términos y la política de privacidad. Cambiarla
// obliga a aceptarlos de nuevo (acepta_terminos_en se renueva).
const currentTermsVersion = "2026-12-v1"

// profileRequest: cuerpo del PUT /api/v1/perfil.
type profileRequest struct {
	FirstName     string `json:"firstName"`
	LastName      string `json:"lastName"`
	CountryCode   string `json:"countryCode"`
	UsageTime     string `json:"usageTime"`
	TimeZone      string `json:"timeZone"`
	Language      string `json:"language"`
	AcceptsTerms  bool   `json:"acceptsTerms"`
	TermsVersion  string `json:"termsVersion"`
	ConfirmsAdult bool   `json:"confirmsAdult"`
}

// validationError: respuesta 400 con el problema de cada campo.
// Códigos: required, too_long, invalid, outdated.
type validationError struct {
	Error  string            `json:"error"`
	Fields map[string]string `json:"fields"`
}

// validateProfile limpia y revisa el formulario. Si fields no está vacío,
// el perfil no se guarda.
func validateProfile(req profileRequest) (profileInput, map[string]string) {
	fields := map[string]string{}
	in := profileInput{
		FirstName:    strings.TrimSpace(req.FirstName),
		LastName:     strings.TrimSpace(req.LastName),
		CountryCode:  strings.ToUpper(strings.TrimSpace(req.CountryCode)),
		UsageTime:    strings.TrimSpace(req.UsageTime),
		TimeZone:     strings.TrimSpace(req.TimeZone),
		Language:     strings.TrimSpace(req.Language),
		TermsVersion: strings.TrimSpace(req.TermsVersion),
	}

	switch n := utf8.RuneCountInString(in.FirstName); {
	case n == 0:
		fields["firstName"] = "required"
	case n > 80:
		fields["firstName"] = "too_long"
	}
	if utf8.RuneCountInString(in.LastName) > 120 {
		fields["lastName"] = "too_long"
	}

	switch {
	case in.CountryCode == "":
		fields["countryCode"] = "required"
	case len(in.CountryCode) != 2 || strings.Trim(in.CountryCode, "ABCDEFGHIJKLMNOPQRSTUVWXYZ") != "":
		fields["countryCode"] = "invalid"
	}

	if in.UsageTime == "" {
		fields["usageTime"] = "required"
	} else if _, err := time.Parse("15:04", in.UsageTime); err != nil {
		fields["usageTime"] = "invalid"
	}

	if in.TimeZone == "" {
		fields["timeZone"] = "required"
	} else if _, err := time.LoadLocation(in.TimeZone); err != nil ||
		len(in.TimeZone) > 50 || in.TimeZone == "Local" {
		fields["timeZone"] = "invalid"
	}

	if in.Language == "" {
		fields["language"] = "required"
	} else if !supportedLangs[in.Language] {
		fields["language"] = "invalid"
	}

	switch {
	case !req.AcceptsTerms:
		fields["acceptsTerms"] = "required"
	case in.TermsVersion != currentTermsVersion:
		// Aceptó otra versión (p. ej. una app vieja): debe ver la vigente.
		fields["termsVersion"] = "outdated"
	}
	if !req.ConfirmsAdult {
		fields["confirmsAdult"] = "required"
	}
	return in, fields
}

// profileHandler atiende GET y PUT de /api/v1/perfil.
func profileHandler(st store, lookupEmail emailLookup) func(http.ResponseWriter, *http.Request, authUser) {
	return func(w http.ResponseWriter, r *http.Request, u authUser) {
		if st == nil {
			writeJSON(w, http.StatusServiceUnavailable, ErrorResponse{Error: "database_unavailable"})
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 10*time.Second)
		defer cancel()

		switch r.Method {
		case http.MethodGet:
			p, err := st.getProfile(ctx, u.Sub)
			switch {
			case err != nil:
				log.Printf("perfil GET %s: %v", u.Sub, err)
				writeJSON(w, http.StatusInternalServerError, ErrorResponse{Error: "database_error"})
			case p == nil:
				writeJSON(w, http.StatusNotFound, ErrorResponse{Error: "profile_not_found"})
			default:
				writeJSON(w, http.StatusOK, p)
			}

		case http.MethodPut:
			var req profileRequest
			r.Body = http.MaxBytesReader(w, r.Body, 16<<10)
			if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
				writeJSON(w, http.StatusBadRequest, ErrorResponse{Error: "invalid_json"})
				return
			}
			in, fields := validateProfile(req)
			if _, bad := fields["countryCode"]; !bad {
				ok, err := st.countryExists(ctx, in.CountryCode)
				if err != nil {
					log.Printf("perfil PUT %s (país): %v", u.Sub, err)
					writeJSON(w, http.StatusInternalServerError, ErrorResponse{Error: "database_error"})
					return
				}
				if !ok {
					fields["countryCode"] = "invalid"
				}
			}
			if len(fields) > 0 {
				writeJSON(w, http.StatusBadRequest, validationError{Error: "validation_failed", Fields: fields})
				return
			}

			email, err := lookupEmail(ctx, u)
			if err != nil {
				log.Printf("perfil PUT %s (correo): %v", u.Sub, err)
				writeJSON(w, http.StatusBadGateway, ErrorResponse{Error: "email_unavailable"})
				return
			}

			p, err := st.saveProfile(ctx, u.Sub, email, in)
			switch {
			case errors.Is(err, errEmailInUse):
				writeJSON(w, http.StatusConflict, ErrorResponse{Error: "email_in_use"})
			case errors.Is(err, errAccountInactive):
				writeJSON(w, http.StatusForbidden, ErrorResponse{Error: "account_inactive"})
			case errors.Is(err, errInvalidCountry):
				writeJSON(w, http.StatusBadRequest, validationError{
					Error: "validation_failed", Fields: map[string]string{"countryCode": "invalid"},
				})
			case err != nil:
				log.Printf("perfil PUT %s: %v", u.Sub, err)
				writeJSON(w, http.StatusInternalServerError, ErrorResponse{Error: "database_error"})
			default:
				writeJSON(w, http.StatusOK, p)
			}

		default:
			w.Header().Set("Allow", "GET, PUT")
			writeJSON(w, http.StatusMethodNotAllowed, ErrorResponse{Error: "method_not_allowed"})
		}
	}
}

// countriesResponse: lista para el desplegable del formulario.
type countriesResponse struct {
	Language  string    `json:"language"`
	Countries []country `json:"countries"`
}

// countriesHandler: GET /api/v1/paises?lang=xx. Idioma no soportado -> es.
func countriesHandler(st store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			writeJSON(w, http.StatusMethodNotAllowed, ErrorResponse{Error: "method_not_allowed"})
			return
		}
		if st == nil {
			writeJSON(w, http.StatusServiceUnavailable, ErrorResponse{Error: "database_unavailable"})
			return
		}
		lang := r.URL.Query().Get("lang")
		if !supportedLangs[lang] {
			lang = "es"
		}
		list, err := st.listCountries(r.Context(), lang)
		if err != nil {
			log.Printf("paises %s: %v", lang, err)
			writeJSON(w, http.StatusInternalServerError, ErrorResponse{Error: "database_error"})
			return
		}
		writeJSON(w, http.StatusOK, countriesResponse{Language: lang, Countries: list})
	}
}
