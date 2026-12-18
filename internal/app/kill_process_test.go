package app

import (
	"io"
	"log"
	"os"
	"os/exec"
	"syscall"
	"testing"
	"time"

	w "github.com/metaspartan/gotui/v5/widgets"
)

func setupKillTest(t *testing.T) {
	t.Helper()
	savedList, savedModal, savedLogger := processList, confirmModal, stderrLogger
	savedProcesses, savedFiltered, savedSearch := lastProcesses, filteredProcesses, searchText
	savedLayout, savedFilterPID := currentConfig.DefaultLayout, filterPID
	savedPending, savedPID, savedStart := killPending, killPID, killStartUsec
	t.Cleanup(func() {
		processList, confirmModal, stderrLogger = savedList, savedModal, savedLogger
		lastProcesses, filteredProcesses, searchText = savedProcesses, savedFiltered, savedSearch
		currentConfig.DefaultLayout, filterPID = savedLayout, savedFilterPID
		killPending, killPID, killStartUsec = savedPending, savedPID, savedStart
	})
	processList = newStickyHeaderList()
	confirmModal = w.NewModal("")
	confirmModal.AddButton("Yes", func() {})
	confirmModal.AddButton("No", func() {})
	stderrLogger = log.New(io.Discard, "", 0)
	searchText, filteredProcesses, filterPID, killPending = "", nil, 0, false
}

func TestKillNeedsLiveProcessList(t *testing.T) {
	setupKillTest(t)
	lastProcesses = []ProcessMetrics{{PID: os.Getpid(), StartUsec: 1}}
	processList.SelectedRow = 1

	currentConfig.DefaultLayout = LayoutGaugesOnly
	attemptKillProcess()
	if killPending {
		t.Fatal("kill modal opened on a layout that does not refresh the process list")
	}

	currentConfig.DefaultLayout = LayoutDefault
	attemptKillProcess()
	if !killPending || killPID != os.Getpid() || killStartUsec != 1 {
		t.Fatalf("kill modal: pending=%v pid=%d start=%d", killPending, killPID, killStartUsec)
	}
}

func TestExecuteKillChecksStartTime(t *testing.T) {
	setupKillTest(t)
	cmd := exec.Command("/bin/sleep", "60")
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	exited := make(chan error, 1)
	go func() { exited <- cmd.Wait() }()
	t.Cleanup(func() { _ = cmd.Process.Kill() })

	pid := cmd.Process.Pid
	start, ok := processStartUsec(pid)
	if !ok || start == 0 {
		t.Fatalf("processStartUsec(%d) = %d, %v", pid, start, ok)
	}

	// Same PID, another start time: the picked process is gone.
	killPID, killStartUsec = pid, start-1
	executeKill()
	select {
	case err := <-exited:
		t.Fatalf("signalled a process with another start time: %v", err)
	case <-time.After(200 * time.Millisecond):
	}

	killPID, killStartUsec = pid, start
	executeKill()
	select {
	case <-exited:
	case <-time.After(5 * time.Second):
		t.Fatal("the selected process was not signalled")
	}
	if status := cmd.ProcessState.Sys().(syscall.WaitStatus); status.Signal() != syscall.SIGTERM {
		t.Fatalf("exit status %v, want SIGTERM", status)
	}
	if _, ok := processStartUsec(pid); ok {
		t.Fatal("an exited process still has a start time")
	}
}
