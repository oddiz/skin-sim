// WorkerPool: run a loop over elements on several processor cores at once.
//
// Why: per Newton iteration the solver evaluates every triangle three times
// (energy in the line search, internal forces, stiffness), and each triangle
// is independent of the others. Modern CPUs (and phones) have 4-16 cores, so
// splitting those loops is close to a free speed-up.
//
// How the results stay exactly the same as on one core: workers only compute
// per-element values into an array (slot k for element k). Adding them up
// into the global energy / force vector / matrix is done afterwards on one
// thread, in element order, so the floating-point sums happen in the same
// order and give bit-identical results whatever the number of threads.
//
// The pool's threads sleep on a condition variable between jobs (no busy
// waiting, so an idle sheet costs no CPU). The pool belongs to a Simulation
// and is joined in its destructor: never a global, because Godot may unload
// and reload the extension's library while the editor runs, and threads
// left running inside an unloaded library crash the program.
//
// Builds without threads (the web build, `threads=no`, has no pthreads)
// compile with SKINSIM_THREADS undefined, and run() simply calls the loop
// body on the calling thread.
#pragma once

#include <algorithm>
#include <functional>

#ifdef SKINSIM_THREADS
#include <atomic>
#include <condition_variable>
#include <mutex>
#include <thread>
#include <vector>
#endif

namespace skinsim {

class WorkerPool {
public:
    // Body of a loop over [begin, end): called with consecutive chunks.
    using Body = std::function<void(int begin, int end)>;

    WorkerPool() {
#ifdef SKINSIM_THREADS
        // One thread per core, minus the calling thread (which works too).
        // Capped: a sheet has a few thousand triangles, and beyond ~8 threads
        // waking them costs more than they save.
        const unsigned cores = std::thread::hardware_concurrency();  // 0 = unknown
        const int extra = std::clamp(static_cast<int>(cores) - 1, 0, 7);
        for (int i = 0; i < extra; ++i) threads_.emplace_back([this] { worker(); });
#endif
    }

    ~WorkerPool() {
#ifdef SKINSIM_THREADS
        {
            std::lock_guard<std::mutex> lock(mutex_);
            quit_ = true;
        }
        wake_.notify_all();
        for (std::thread& t : threads_) t.join();
#endif
    }

    WorkerPool(const WorkerPool&) = delete;
    WorkerPool& operator=(const WorkerPool&) = delete;

    // Run body over [0, n) and return when all of it is done. Small loops
    // run on the calling thread: waking workers costs ~10-50 microseconds.
    // `min_per_thread`: items worth waking a thread for (1: each is a big job).
    void run(int n, const Body& body, int min_per_thread = 64) {
#ifdef SKINSIM_THREADS
        if (threads_.empty() || n < 2 * min_per_thread) {
            body(0, n);
            return;
        }
        const int workers = static_cast<int>(threads_.size()) + 1;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            job_ = &body;
            n_ = n;
            // A few chunks per thread, so a thread that finishes early (or
            // was descheduled by the OS) does not leave the others waiting.
            chunk_ = std::max({1, min_per_thread / 4, n / (4 * workers)});
            next_.store(0);
            busy_ = static_cast<int>(threads_.size());
            ++generation_;
        }
        wake_.notify_all();
        work();  // the calling thread takes chunks too
        std::unique_lock<std::mutex> lock(mutex_);
        done_.wait(lock, [this] { return busy_ == 0; });
        job_ = nullptr;
#else
        (void)min_per_thread;
        body(0, n);
#endif
    }

private:
#ifdef SKINSIM_THREADS
    void work() {
        for (;;) {
            const int begin = next_.fetch_add(chunk_);
            if (begin >= n_) return;
            (*job_)(begin, std::min(n_, begin + chunk_));
        }
    }

    void worker() {
        unsigned long long seen = 0;
        for (;;) {
            {
                std::unique_lock<std::mutex> lock(mutex_);
                wake_.wait(lock, [&] { return quit_ || generation_ != seen; });
                if (quit_) return;
                seen = generation_;
            }
            work();
            std::lock_guard<std::mutex> lock(mutex_);
            if (--busy_ == 0) done_.notify_one();
        }
    }

    std::vector<std::thread> threads_;
    std::mutex mutex_;
    std::condition_variable wake_, done_;
    const Body* job_ = nullptr;
    int n_ = 0, chunk_ = 1, busy_ = 0;
    std::atomic<int> next_{0};
    unsigned long long generation_ = 0;
    bool quit_ = false;
#endif
};

}  // namespace skinsim
