FROM golang:1.26 AS build
WORKDIR /src
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /daybook ./server

FROM scratch
COPY --from=build /daybook /daybook
EXPOSE 8750
ENTRYPOINT ["/daybook", "serve", "--dir", "/notes"]
