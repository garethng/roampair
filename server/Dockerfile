FROM golang:1.26-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /roampair-relay ./cmd/roampair-relay

FROM alpine:3.22
RUN adduser -D -H -u 10001 roampair
USER roampair
COPY --from=build /roampair-relay /usr/local/bin/roampair-relay
ENV PORT=8080
EXPOSE 8080
ENTRYPOINT ["roampair-relay"]
