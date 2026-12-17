package app

import (
	"sync"
	"testing"
)

func TestGetTBBridgeMembersConcurrent(t *testing.T) {
	const workers = 4
	start := make(chan struct{})
	var wg sync.WaitGroup
	wg.Add(workers)
	for range workers {
		go func() {
			defer wg.Done()
			<-start
			members := getTBBridgeMembers()
			_ = members["bridge0"]
		}()
	}
	close(start)
	wg.Wait()
}
