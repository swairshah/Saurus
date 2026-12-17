package main

// sessionDescribeBlock handles session.describe_block.
func (c *call) sessionDescribeBlock() (any, error) {
	b := c.b
	return M{"block": publicBlock(b, true), "api": blockAPI}, nil
}

// sessionSetBlockLabel handles session.set_block_label.
func (c *call) sessionSetBlockLabel() (any, error) {
	d, p, s, detached, ev, b := c.d, c.p, c.s, c.detached, c.ev, c.b
	label, err := normalizedLabel(p, "label")
	if err != nil {
		return nil, err
	}
	if b.Label == first(label, defaultLabel("Block", b.ID)) {
		return M{"revision": s.Revision}, nil
	}
	b.Label = first(label, defaultLabel("Block", b.ID))
	ev["label"] = b.Label
	if detached != nil {
		d.event("block_label_changed", ev)
		return M{"revision": s.Revision}, nil
	}
	return c.done("block_label_changed")
}
