package server

import (
	"context"
	"net/http"
	"sync"
	"time"
)

// Hintergrund-Jobs: work that runs without a request, at most one run of a job at a
// time. The sysadmin sees them in the dashboard under Jobs, switches them on and off
// and starts or stops a run by hand. Switched on, a job runs when the server starts
// and then every so often; switched off, only when started by hand. Whether a job is
// on is kept in the table jobs; how far a run got only in this process.

// job is what a background job is; see jobList for those there are.
type job struct {
	name        string // in the routes and the table jobs
	title       string
	description string
	every       time.Duration // between runs while it is on
	onByDefault bool
	run         func(ctx context.Context, p *jobProgress) error
}

// jobList is all the jobs there are.
func (s *Server) jobList() []job {
	return []job{s.photoViewJob()}
}

// jobProgress is how far a run got, for the dashboard.
type jobProgress struct {
	mu          sync.Mutex
	done, total int
}

func (p *jobProgress) setTotal(n int) {
	p.mu.Lock()
	p.total = n
	p.mu.Unlock()
}

func (p *jobProgress) add(n int) {
	p.mu.Lock()
	p.done += n
	p.total = max(p.total, p.done)
	p.mu.Unlock()
}

type jobState struct {
	job
	mu         sync.Mutex
	enabled    bool
	cancel     context.CancelFunc // while a run goes on
	progress   *jobProgress       // of the run going on or the last one
	startedAt  string
	finishedAt string
	lastError  string
}

type jobs struct {
	s      *Server
	list   []*jobState
	byName map[string]*jobState
}

// loadJobs reads which jobs are on; a job not in the table yet gets its default.
func (s *Server) loadJobs(ctx context.Context) (*jobs, error) {
	all := &jobs{s: s, byName: map[string]*jobState{}}
	for _, j := range s.jobList() {
		if _, err := s.db.ExecContext(ctx, `INSERT INTO jobs (name, enabled, updated_at) VALUES (?, ?, ?) ON CONFLICT DO NOTHING`,
			j.name, j.onByDefault, now()); err != nil {
			return nil, err
		}
		state := &jobState{job: j}
		if err := s.db.QueryRowContext(ctx, `SELECT enabled = 1 FROM jobs WHERE name = ?`, j.name).Scan(&state.enabled); err != nil {
			return nil, err
		}
		all.list = append(all.list, state)
		all.byName[j.name] = state
	}
	return all, nil
}

// runAll starts each job that is on now and then every so often, as long as ctx lasts.
func (all *jobs) runAll(ctx context.Context) {
	for _, state := range all.list {
		go func() {
			ticker := time.NewTicker(state.every)
			defer ticker.Stop()
			for {
				state.mu.Lock()
				on := state.enabled
				state.mu.Unlock()
				if on {
					all.start(ctx, state)
				}
				select {
				case <-ctx.Done():
					return
				case <-ticker.C:
				}
			}
		}()
	}
}

// start begins a run unless one goes on already, which it tells by false.
func (all *jobs) start(ctx context.Context, state *jobState) bool {
	state.mu.Lock()
	defer state.mu.Unlock()
	if state.cancel != nil {
		return false
	}
	ctx, cancel := context.WithCancel(context.WithoutCancel(ctx))
	progress := &jobProgress{}
	state.cancel, state.progress, state.startedAt, state.finishedAt, state.lastError = cancel, progress, now(), "", ""
	go func() {
		err := state.run(ctx, progress)
		stopped := ctx.Err() != nil
		cancel()
		state.mu.Lock()
		state.cancel, state.finishedAt = nil, now()
		switch {
		case stopped:
			state.lastError = "Abgebrochen"
		case err != nil:
			state.lastError = err.Error()
		}
		state.mu.Unlock()
		if err != nil && !stopped {
			all.s.logEntry("job "+state.name, logScope{}, 0, err.Error())
		}
	}()
	return true
}

// stop ends the run going on, if any.
func (state *jobState) stop() {
	state.mu.Lock()
	defer state.mu.Unlock()
	if state.cancel != nil {
		state.cancel()
	}
}

func (state *jobState) view() map[string]any {
	state.mu.Lock()
	defer state.mu.Unlock()
	out := map[string]any{
		"name": state.name, "title": state.title, "description": state.description,
		"every_minutes": int(state.every / time.Minute), "enabled": state.enabled, "running": state.cancel != nil,
		"started_at": state.startedAt, "finished_at": state.finishedAt, "error": state.lastError,
		"done": 0, "total": 0,
	}
	if p := state.progress; p != nil {
		p.mu.Lock()
		out["done"], out["total"] = p.done, p.total
		p.mu.Unlock()
	}
	return out
}

func (s *Server) jobOf(r *http.Request) (*jobState, error) {
	state := s.jobs.byName[r.PathValue("name")]
	if state == nil {
		return nil, errNotFound
	}
	return state, nil
}

func (s *Server) adminJobs(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	out := make([]map[string]any, 0, len(s.jobs.list))
	for _, state := range s.jobs.list {
		out = append(out, state.view())
	}
	writeJSON(w, http.StatusOK, out)
	return nil
}

// adminSetJob switches a job on, which starts a run, or off, which stops the run going on.
func (s *Server) adminSetJob(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	state, err := s.jobOf(r)
	if err != nil {
		return err
	}
	var in struct {
		Enabled *bool `json:"enabled"`
	}
	if err := readJSON(w, r, &in); err != nil {
		return err
	}
	if in.Enabled == nil {
		return fail(http.StatusBadRequest, "enabled fehlt")
	}
	if _, err := s.db.ExecContext(r.Context(), `UPDATE jobs SET enabled = ?, updated_at = ? WHERE name = ?`,
		*in.Enabled, now(), state.name); err != nil {
		return err
	}
	state.mu.Lock()
	state.enabled = *in.Enabled
	state.mu.Unlock()
	if *in.Enabled {
		s.jobs.start(s.background, state)
	} else {
		state.stop()
	}
	writeJSON(w, http.StatusOK, state.view())
	return nil
}

// adminRunJob starts a run by hand, also of a job that is off.
func (s *Server) adminRunJob(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	state, err := s.jobOf(r)
	if err != nil {
		return err
	}
	if !s.jobs.start(s.background, state) {
		return fail(http.StatusConflict, "Der Job läuft bereits.")
	}
	writeJSON(w, http.StatusOK, state.view())
	return nil
}

func (s *Server) adminStopJob(w http.ResponseWriter, r *http.Request, c reqCtx) error {
	state, err := s.jobOf(r)
	if err != nil {
		return err
	}
	state.stop()
	writeJSON(w, http.StatusOK, state.view())
	return nil
}

// jobPause waits between the steps of a job so that requests keep their share of the
// processor; false if the run was stopped meanwhile.
func jobPause(ctx context.Context, d time.Duration) bool {
	select {
	case <-ctx.Done():
		return false
	case <-time.After(d):
		return true
	}
}
