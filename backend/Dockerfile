FROM golang:1.25.5-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY backend ./backend
COPY db ./db
RUN CGO_ENABLED=0 go build -trimpath -o /fwd-api ./backend/cmd/api

FROM alpine:3.23.2
COPY --from=build /fwd-api /usr/local/bin/fwd-api
USER 65532:65532
EXPOSE 8081
ENTRYPOINT ["fwd-api"]
