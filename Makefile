FLAGS = -trimpath -ldflags="-s -w"

daybook: $(shell find . -name '*.go' -o -path './clients/web/*')
	go build $(FLAGS) -o daybook ./server

test:
	go vet ./...
	go test -race ./...

# Binaries for the Home Assistant app, and the command for Macs.
dist:
	CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build $(FLAGS) -o homeassistant/daybook/daybook-linux-amd64 ./server
	CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build $(FLAGS) -o homeassistant/daybook/daybook-linux-aarch64 ./server
	CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build $(FLAGS) -o dist/daybook-macos ./server

.PHONY: test dist
