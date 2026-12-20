package main

import (
	"context"
	"os"
	"os/signal"
	"syscall"
	"time"

	"go.mau.fi/whatsmeow"
	"go.mau.fi/whatsmeow/types/events"
)

func runPair(cfg Config, args cliArgs) int {
	sess, container, err := openSession(cfg)
	if err != nil {
		emitJSON(map[string]any{"type": "error", "message": err.Error()})
		return 1
	}
	defer container.Close()
	defer sess.archive.Close()

	if sess.client.Store.ID != nil {
		markPaired(cfg.DataDir, true)
		jid, phone := pairedPhone(sess.client.Store.ID)
		emitJSON(map[string]any{"type": "paired", "jid": jid, "phone": phone})
		return 0
	}

	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(args.Timeout)*time.Second)
	defer cancel()

	done := make(chan int, 1)
	sess.client.AddEventHandler(func(evt any) {
		switch evt.(type) {
		case *events.PairSuccess:
			markPaired(cfg.DataDir, true)
			jid, phone := pairedPhone(sess.client.Store.ID)
			emitJSON(map[string]any{"type": "paired", "jid": jid, "phone": phone})
			select {
			case done <- 0:
			default:
			}
		case *events.PairError:
			emitJSON(map[string]any{"type": "error", "message": "pairing failed"})
			select {
			case done <- 1:
			default:
			}
		}
	})

	qrChan, err := sess.client.GetQRChannel(ctx)
	if err != nil {
		emitJSON(map[string]any{"type": "error", "message": err.Error()})
		return 1
	}
	if err := sess.client.Connect(); err != nil {
		emitJSON(map[string]any{"type": "error", "message": err.Error()})
		return 1
	}
	defer sess.client.Disconnect()

	pairRequested := false
	go func() {
		for item := range qrChan {
			switch item.Event {
			case "code":
				if args.Mode == "pair-code" {
					if pairRequested {
						continue
					}
					pairRequested = true
					code, err := sess.client.PairPhone(ctx, args.Phone, true, whatsmeow.PairClientChrome, "Chrome (Mac OS)")
					if err != nil {
						emitJSON(map[string]any{"type": "error", "message": err.Error()})
						select {
						case done <- 1:
						default:
						}
						return
					}
					emitJSON(map[string]any{"type": "pair_code", "code": formatPairCode(code)})
				} else {
					emitJSON(map[string]any{"type": "qr", "code": item.Code})
				}
			case "success":
				markPaired(cfg.DataDir, true)
				jid, phone := pairedPhone(sess.client.Store.ID)
				emitJSON(map[string]any{"type": "paired", "jid": jid, "phone": phone})
				select {
				case done <- 0:
				default:
				}
			case "timeout":
				emitJSON(map[string]any{"type": "error", "message": "pairing timed out"})
				select {
				case done <- 4:
				default:
				}
			default:
				if item.Event != "" && item.Event != "code" {
					emitJSON(map[string]any{"type": "error", "message": item.Event})
				}
			}
		}
	}()

	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGINT, syscall.SIGTERM)
	select {
	case code := <-done:
		time.Sleep(1500 * time.Millisecond)
		return code
	case <-ctx.Done():
		emitJSON(map[string]any{"type": "error", "message": "pairing timed out"})
		return 4
	case <-sig:
		return 1
	}
}
