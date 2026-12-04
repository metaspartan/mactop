package app

import (
	"fmt"
	"os"
	"os/signal"
	"syscall"
)

func noTUIRequested() bool {
	if !noTUI {
		return false
	}
	if !menubar && !overlay {
		fmt.Fprintln(os.Stderr, "--no-tui needs --menubar or --overlay: without the TUI there is nothing else to show")
		os.Exit(2)
	}
	return true
}

func runWithoutTUI() {
	if err := initSocMetrics(); err != nil {
		fmt.Fprintf(os.Stderr, "failed to initialize metrics: %v\n", err)
		os.Exit(1)
	}

	if prometheusPort != "" {
		startPrometheusServer(prometheusPort)
	}

	startBackgroundWorkers()
	if !workersRunning() {
		os.Exit(1)
	}

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
	go func() {
		<-sigCh
		exitWithoutTUI()
	}()

	go collectNetDiskMetrics(done, netdiskMetricsChan)
	go keepNetDiskMetricsCurrent(done)

	collectMetrics(done, cpuMetricsChan, gpuMetricsChan, tbNetStatsChan, make(chan struct{}, 1))
}

func workersRunning() bool {
	menubarMu.Lock()
	menubarUp := menubarWorkerCmd != nil
	menubarMu.Unlock()
	overlayMu.Lock()
	overlayUp := overlayWorkerCmd != nil
	overlayMu.Unlock()
	return menubarUp || overlayUp
}

func keepNetDiskMetricsCurrent(done chan struct{}) {
	for {
		select {
		case <-done:
			return
		case netDisk := <-netdiskMetricsChan:
			renderMutex.Lock()
			lastNetDiskMetrics = netDisk
			renderMutex.Unlock()
		}
	}
}

func workerQuitEndsProcess(isMenubar bool, waitErr error) bool {
	if !noTUI || waitErr != nil {
		return false
	}
	return isMenubar || !menubar
}

func exitWithoutTUI() {
	shutdownOnce.Do(func() {
		cleanupFanControl()
		shutdownWorkers()
		os.Exit(0)
	})
}
