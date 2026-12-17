package main

import "time"

// A session view already identifies every pane and its layout. Titles,
// foreground processes and agent reports do not determine the display grid.
// Read them independently so the first measured watch can use the control
// connection while the sidebar loads.
type startupMetadata struct {
	inspections map[string]paneInspection
	ready       chan error
}

func (r *publicClient) inspectStartup(batch controlBatch) error {
	for len(batch) > 0 {
		n := min(len(batch), maxInspectionBatch)
		replies := make(chan M, n)
		pending := &pendingBatch{batch[0].method, make(map[string]*controlQuery, n)}
		for _, q := range batch[:n] {
			id, err := r.sendRequest(asyncPrefix, q.method, q.params, replies)
			if err != nil {
				r.asyncReplies.Delete(id)
				return err
			}
			pending.replies[id] = q
		}
		if err := r.receiveFrom(replies, pending, 12*time.Second); err != nil {
			return err
		}
		batch = batch[n:]
	}
	return nil
}

func (d *publicDesktop) startMetadata(batch controlBatch, inspections map[string]paneInspection) bool {
	if len(batch) == 0 || len(d.details) != 0 || len(d.previews) == 0 || d.startup != nil {
		return false
	}
	// Plugins and onboarding panes need their method list or current step
	// before the Mac can construct the correct view.
	for _, info := range inspections {
		if info.process == nil {
			return false
		}
	}
	for bid := range inspections {
		d.details[bid] = M{"metadata_pending": true, "program": "Terminal"}
	}
	ready := make(chan error, 1)
	d.startup = &startupMetadata{inspections, ready}
	go func() { ready <- d.inspectStartup(batch) }()
	return true
}

func (d *publicDesktop) finishMetadata(err error) error {
	info := d.startup
	d.startup = nil
	if err != nil {
		return err
	}
	d.applyInspections(info.inspections)
	// Reconcile any changes recorded since the layout, including exits and
	// moved panes, before publishing the completed sidebar.
	d.signal()
	return nil
}

func (d *publicDesktop) applyInspections(inspections map[string]paneInspection) {
	for bid, info := range inspections {
		d.mu.Lock()
		info.work = d.work[bid]
		d.mu.Unlock()
		details := info.details()
		d.noteCompletion(bid, details)
		// macOS login can be the foreground process before the user's
		// shell appears. Its process report has no working directory.
		if info.process != nil && str(details, "cwd") == "" {
			details["cwd"] = first(d.launches[bid].cwd, str(d.details[bid], "cwd"))
		}
		d.details[bid] = details
	}
}
