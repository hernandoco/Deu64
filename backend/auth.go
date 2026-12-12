package main

/*
	 ----------------------------------------------------------------------
			Autenticación con Cognito (12-dic-2026)
	   ----------------------------------------------------------------------
	La app manda el access token de Cognito en "Authorization: Bearer ...".
	Aquí se valida con las claves públicas del user pool (JWKS): firma,
	vencimiento, emisor, que sea un access token y que sea de nuestra app.
	En AWS esto lo hará el JWT Authorizer de API Gateway; mientras tanto, en
	local, lo hace el backend.
*/

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/MicahParks/keyfunc/v3"
	"github.com/golang-jwt/jwt/v5"
)

// Configuración de Cognito. Coincide con lib/config/auth_config.dart de la
// app; se puede cambiar con variables de entorno.
var (
	cognitoRegion     = envOr("COGNITO_REGION", "us-east-2")
	cognitoUserPoolID = envOr("COGNITO_USER_POOL_ID", "us-east-2_RlzSOWfNF")
	cognitoClientID   = envOr("COGNITO_CLIENT_ID", "79svdmo6ic9rnvpnqk84n60ub5")
	cognitoDomain     = envOr("COGNITO_DOMAIN", "https://us-east-2rlzsowfnf.auth.us-east-2.amazoncognito.com")
)

func envOr(name, def string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return def
}

func cognitoIssuer() string {
	return fmt.Sprintf("https://cognito-idp.%s.amazonaws.com/%s", cognitoRegion, cognitoUserPoolID)
}

// cognitoClaims: datos del access token de Cognito que se usan.
type cognitoClaims struct {
	TokenUse string `json:"token_use"` // "access" o "id"
	ClientID string `json:"client_id"` // App client que pidió el token
	Scope    string `json:"scope"`
	jwt.RegisteredClaims
}

// authUser: usuario autenticado de la petición.
type authUser struct {
	Sub         string // identificador de Cognito (UUID)
	AccessToken string // se usa para pedir el correo a /oauth2/userInfo
}

type tokenVerifier struct {
	keyfunc  jwt.Keyfunc
	issuer   string
	clientID string
}

// newCognitoVerifier descarga las claves públicas del user pool. Si no hay
// red al arrancar, no falla: vuelve a intentarlo (y cada hora las renueva).
func newCognitoVerifier(ctx context.Context) (*tokenVerifier, error) {
	jwks := cognitoIssuer() + "/.well-known/jwks.json"
	k, err := keyfunc.NewDefaultCtx(ctx, []string{jwks})
	if err != nil {
		return nil, err
	}
	return &tokenVerifier{keyfunc: k.Keyfunc, issuer: cognitoIssuer(), clientID: cognitoClientID}, nil
}

var errUnauthorized = errors.New("unauthorized")

// verify valida el token y devuelve el sub. Cualquier problema es
// errUnauthorized (el detalle va al log, no al cliente).
func (v *tokenVerifier) verify(raw string) (string, error) {
	claims := &cognitoClaims{}
	_, err := jwt.ParseWithClaims(raw, claims, v.keyfunc,
		jwt.WithValidMethods([]string{"RS256"}),
		jwt.WithIssuer(v.issuer),
		jwt.WithExpirationRequired(),
		jwt.WithLeeway(30*time.Second),
	)
	switch {
	case err != nil:
		log.Printf("token rechazado: %v", err)
	case claims.TokenUse != "access":
		log.Printf("token rechazado: token_use=%q (se espera el access token)", claims.TokenUse)
	case claims.ClientID != v.clientID:
		log.Printf("token rechazado: client_id=%q no es el de la app", claims.ClientID)
	case claims.Subject == "":
		log.Printf("token rechazado: sin sub")
	default:
		return claims.Subject, nil
	}
	return "", errUnauthorized
}

// withAuth exige un access token válido. Sin verificador (no se pudo
// configurar) responde 503 en lugar de dejar pasar.
func withAuth(v *tokenVerifier, next func(http.ResponseWriter, *http.Request, authUser)) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if v == nil {
			writeJSON(w, http.StatusServiceUnavailable, ErrorResponse{Error: "auth_unavailable"})
			return
		}
		raw, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
		if !ok || raw == "" {
			w.Header().Set("WWW-Authenticate", `Bearer`)
			writeJSON(w, http.StatusUnauthorized, ErrorResponse{Error: "missing_token"})
			return
		}
		sub, err := v.verify(raw)
		if err != nil {
			w.Header().Set("WWW-Authenticate", `Bearer error="invalid_token"`)
			writeJSON(w, http.StatusUnauthorized, ErrorResponse{Error: "invalid_token"})
			return
		}
		next(w, r, authUser{Sub: sub, AccessToken: raw})
	}
}

// emailLookup obtiene el correo del usuario. El access token de Cognito no
// trae el correo; se pide a /oauth2/userInfo con el mismo token.
type emailLookup func(ctx context.Context, u authUser) (string, error)

func cognitoUserInfoEmail(client *http.Client) emailLookup {
	return func(ctx context.Context, u authUser) (string, error) {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, cognitoDomain+"/oauth2/userInfo", nil)
		if err != nil {
			return "", err
		}
		req.Header.Set("Authorization", "Bearer "+u.AccessToken)
		res, err := client.Do(req)
		if err != nil {
			return "", err
		}
		defer res.Body.Close()
		if res.StatusCode != http.StatusOK {
			return "", fmt.Errorf("userInfo respondió %d", res.StatusCode)
		}
		var info struct {
			Sub           string `json:"sub"`
			Email         string `json:"email"`
			EmailVerified any    `json:"email_verified"` // Cognito lo manda como "true" o true
		}
		if err := json.NewDecoder(res.Body).Decode(&info); err != nil {
			return "", err
		}
		if info.Sub != u.Sub {
			return "", errors.New("userInfo devolvió otro usuario")
		}
		if info.Email == "" {
			return "", errors.New("userInfo sin correo")
		}
		if fmt.Sprint(info.EmailVerified) != "true" {
			return "", errors.New("el correo no está verificado")
		}
		return info.Email, nil
	}
}
