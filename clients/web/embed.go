// Package web holds the web app, which the server carries inside itself.
package web

import "embed"

//go:embed *.html *.css *.js *.svg
var Files embed.FS
