//go:build fuyao_trim

package adapter

import (
	"fmt"

	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/common/structure"
	C "github.com/metacubex/mihomo/constant"
)

// 扶摇裁剪版 parser: 只留实际下发四协议 + direct/dns/reject。
func ParseProxy(mapping map[string]any, options ...ProxyOption) (C.Proxy, error) {
	decoder := structure.NewDecoder(structure.Option{TagName: "proxy", WeaklyTypedInput: true, KeyReplacer: structure.DefaultKeyReplacer})
	proxyType, existType := mapping["type"].(string)
	if !existType {
		return nil, fmt.Errorf("missing type")
	}
	opt := applyProxyOptions(options...)
	basicOption := outbound.BasicOption{
		DialerForAPI: opt.DialerForAPI,
		TunnelForAPI: opt.TunnelForAPI,
		ProviderName: opt.ProviderName,
	}
	var (
		proxy outbound.ProxyAdapter
		err   error
	)
	switch proxyType {
	case "ss":
		o := &outbound.ShadowSocksOption{BasicOption: basicOption}
		if err = decoder.Decode(mapping, o); err == nil {
			proxy, err = outbound.NewShadowSocks(*o)
		}
	case "vless":
		o := &outbound.VlessOption{BasicOption: basicOption}
		if err = decoder.Decode(mapping, o); err == nil {
			proxy, err = outbound.NewVless(*o)
		}
	case "trojan":
		o := &outbound.TrojanOption{BasicOption: basicOption}
		if err = decoder.Decode(mapping, o); err == nil {
			proxy, err = outbound.NewTrojan(*o)
		}
	case "hysteria2":
		o := &outbound.Hysteria2Option{BasicOption: basicOption}
		if err = decoder.Decode(mapping, o); err == nil {
			proxy, err = outbound.NewHysteria2(*o)
		}
	case "direct":
		o := &outbound.DirectOption{BasicOption: basicOption}
		if err = decoder.Decode(mapping, o); err == nil {
			proxy = outbound.NewDirectWithOption(*o)
		}
	case "dns":
		o := &outbound.DnsOption{BasicOption: basicOption}
		if err = decoder.Decode(mapping, o); err == nil {
			proxy = outbound.NewDnsWithOption(*o)
		}
	case "reject":
		o := &outbound.RejectOption{BasicOption: basicOption}
		if err = decoder.Decode(mapping, o); err == nil {
			proxy = outbound.NewRejectWithOption(*o)
		}
	default:
		return nil, fmt.Errorf("unsupport proxy type: %s (fuyao_trim)", proxyType)
	}
	if err != nil {
		return nil, err
	}
	proxy = outbound.NewAutoCloseProxyAdapter(proxy)
	return NewProxy(proxy), nil
}

type proxyOption struct {
	DialerForAPI C.Dialer
	TunnelForAPI C.Tunnel
	ProviderName string
}

func applyProxyOptions(options ...ProxyOption) proxyOption {
	opt := proxyOption{}
	for _, o := range options {
		o(&opt)
	}
	return opt
}

type ProxyOption func(opt *proxyOption)

func WithDialerForAPI(dialer C.Dialer) ProxyOption {
	return func(opt *proxyOption) { opt.DialerForAPI = dialer }
}

func WithTunnelForAPI(tunnel C.Tunnel) ProxyOption {
	return func(opt *proxyOption) { opt.TunnelForAPI = tunnel }
}

func WithProviderName(name string) ProxyOption {
	return func(opt *proxyOption) { opt.ProviderName = name }
}
