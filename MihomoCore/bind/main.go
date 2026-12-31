// Libmihomo 最小 gomobile 绑定层（裁剪版 v1.19.36，fuyao_trim 标签）
// 只暴露 Start/Stop/MemoryMB，YAML 由扶摇 MihomoConfig 生成，
// utun fd 已由扩展填进配置 tun.file-descriptor。
package libmihomo

import (
	"errors"
	"runtime"
	"runtime/debug"
	"sync"

	"github.com/metacubex/mihomo/config"
	"github.com/metacubex/mihomo/constant"
	"github.com/metacubex/mihomo/hub/executor"
	_ "github.com/sagernet/gomobile/bind"
)

var mu sync.Mutex
var running bool

func Start(yamlConfig string, homeDir string) error {
	mu.Lock()
	defer mu.Unlock()
	if running {
		return errors.New("already running")
	}
	debug.SetMemoryLimit(24 << 20)
	debug.SetGCPercent(20)
	if homeDir != "" {
		constant.SetHomeDir(homeDir)
	}
	cfg, err := config.Parse([]byte(yamlConfig))
	if err != nil {
		return err
	}
	executor.ApplyConfig(cfg, true)
	running = true
	return nil
}

func Stop() {
	mu.Lock()
	defer mu.Unlock()
	if !running {
		return
	}
	executor.Shutdown()
	running = false
	runtime.GC()
	debug.FreeOSMemory()
}

func MemoryMB() float64 {
	var m runtime.MemStats
	runtime.ReadMemStats(&m)
	return float64(m.HeapInuse+m.StackInuse) / 1048576
}
