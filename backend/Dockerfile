FROM golang:1.25.5-alpine AS build
WORKDIR /src
ENV GOFLAGS=-buildvcs=false
COPY go.mod go.sum ./
RUN go mod download
COPY backend ./backend
COPY db ./db
RUN CGO_ENABLED=0 go build -trimpath -o /fwd-api ./backend/cmd/api && \
    CGO_ENABLED=0 go build -trimpath -o /fwd-webhook-worker ./backend/cmd/webhook-worker && \
    CGO_ENABLED=0 go build -trimpath -o /fwd-production-migrate ./backend/cmd/production-migrate && \
    CGO_ENABLED=0 go build -trimpath -o /fwd-production-api ./backend/cmd/production-api && \
    CGO_ENABLED=0 go build -trimpath -o /fwd-production-preflight ./backend/cmd/production-preflight && \
    CGO_ENABLED=0 go build -trimpath -o /fwd-voucher-worker ./backend/cmd/voucher-worker && \
    CGO_ENABLED=0 go build -trimpath -o /fwd-telegram-delivery-worker ./backend/cmd/telegram-delivery-worker && \
    CGO_ENABLED=0 go build -trimpath -o /fwd-payout-expiry-worker ./backend/cmd/payout-expiry-worker

FROM alpine:3.23.2
COPY --from=build /fwd-api /usr/local/bin/fwd-api
COPY --from=build /fwd-webhook-worker /usr/local/bin/fwd-webhook-worker
COPY --from=build /fwd-production-migrate /usr/local/bin/fwd-production-migrate
COPY --from=build /fwd-production-api /usr/local/bin/fwd-production-api
COPY --from=build /fwd-production-preflight /usr/local/bin/fwd-production-preflight
COPY --from=build /fwd-voucher-worker /usr/local/bin/fwd-voucher-worker
COPY --from=build /fwd-telegram-delivery-worker /usr/local/bin/fwd-telegram-delivery-worker
COPY --from=build /fwd-payout-expiry-worker /usr/local/bin/fwd-payout-expiry-worker
RUN mkdir -p /var/lib/fwd/keys && chown 65532:65532 /var/lib/fwd/keys
USER 65532:65532
EXPOSE 8081
ENTRYPOINT ["fwd-api"]
