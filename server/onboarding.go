package main

// Onboarding stores a client-defined step. The server tracks changes, including
// returning to the beginning, without maintaining its own list of UI pages.
var onboardingOptions = M{"type": "object", "properties": M{"step": M{"type": "string"}}, "additionalProperties": false}
var onboardingState = M{"type": "object", "properties": M{"step": M{"type": "string"}, "generation": M{"type": "integer", "minimum": 0}}, "required": []string{"generation"}, "additionalProperties": false}
var onboardingAPI = M{"methods": M{
	"state":    M{"input_schema": M{"type": "object", "additionalProperties": false}, "output_schema": onboardingState},
	"set_step": M{"input_schema": M{"type": "object", "properties": onboardingOptions["properties"], "required": []string{"step"}, "additionalProperties": false}, "output_schema": onboardingState},
}, "events": M{"step_changed": onboardingState}}

func (b *Block) onboardingState() M {
	m := M{"generation": b.Generation}
	if b.Step != "" {
		m["step"] = b.Step
	}
	return m
}
func (d *Server) onboardingMethod(b *Block, name string, p M) (any, error) {
	switch name {
	case "state":
	case "set_step":
		step, ok := obj(p, "args")["step"].(string)
		if !ok {
			return nil, badRequest("step must be a string")
		}
		if step != b.Step {
			b.Step = step
			b.Generation++
			ev := b.onboardingState()
			ev["block_id"], ev["session_id"] = b.ID, b.Session
			d.event("onboarding.step_changed", ev)
		}
	default:
		return nil, &requestError{"method_not_found", "unknown onboarding method", 404}
	}
	return b.onboardingState(), nil
}
