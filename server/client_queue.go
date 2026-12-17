package main

import (
	"fmt"
	"strings"
)

// Resolve once for the entire queue. A subsequently disconnected desktop
// must never redirect the remaining actions to a different window.
func (r *publicClient) queueTarget(id string) (string, error) {
	if id != "" {
		return id, nil
	}
	row, err := r.target("", "client", "", "")
	if _, missing := err.(*targetError); missing {
		return "", fmt.Errorf("no client is targeted. Use -C.")
	}
	return str(row, "client_id"), err
}

func (r *publicClient) performQueued(target, origin string, item M) error {
	args := fields(item, "action args")
	args["client_id"], args["origin"] = target, origin
	_, err := r.call("client.perform", args)
	if failure, ok := asRequestError(err); ok {
		return fmt.Errorf("%s", strings.TrimPrefix(failure.message, "client.perform: "))
	}
	return err
}

func (r *publicClient) deliverQueue(name, target, origin string, reply M, named bool) error {
	items := asMaps(reply, "client_actions")
	if len(items) == 0 {
		return nil
	}
	id, err := r.queueTarget(target)
	if err != nil && named {
		if len(items) == 1 {
			return fmt.Errorf("%s ran, but its client action was not delivered: %w", name, err)
		}
		return fmt.Errorf("%s ran, but its %d client actions were not delivered: %w", name, len(items), err)
	}
	for i, item := range items {
		if err == nil {
			err = r.performQueued(id, origin, item)
		}
		if err != nil {
			return fmt.Errorf("%s ran, but client action %d of %d, %s, failed: %w", name, i+1, len(items), str(item, "action"), err)
		}
	}
	return nil
}
