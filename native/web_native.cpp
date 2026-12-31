extern "C" {
#include <lua.h>
#include <lauxlib.h>
}
#include <sqlite3.h>
#include <sodium.h>
#if __has_include("cqueues_wakeup.h")
#include "cqueues_wakeup.h"
#define WEB_SQLITE_NOTIFIER 1
#endif
#include <atomic>
#include <condition_variable>
#include <chrono>
#include <cstdint>
#include <cstring>
#include <deque>
#include <filesystem>
#include <fstream>
#include <memory>
#include <mutex>
#include <new>
#include <optional>
#include <stdexcept>
#include <string>
#include <thread>
#include <utility>
#include <variant>
#include <vector>

namespace {
using Value = std::variant<std::monostate, int64_t, double, std::string, bool>;
using Row = std::vector<std::pair<std::string, Value>>;
using Clock = std::chrono::steady_clock;
struct SqlTiming {
    Clock::time_point submitted, enqueued, started, finished, observed;
    std::optional<double> commit_step_ms;
};
double milliseconds(Clock::duration interval) {
    return std::chrono::duration<double, std::milli>(interval).count();
}
struct Job {
    std::string op, a, b;
    std::vector<Value> params;
    std::vector<Row> rows;
    Value result;
    int64_t changes = 0, id = 0;
    std::string error;
    std::optional<SqlTiming> timing;
#ifdef WEB_SQLITE_NOTIFIER
    std::mutex completion;
    cq_wakeup_producer_v1 notifier{};
    ~Job() {
        if (notifier.context) notifier.release(notifier.context);
    }
#endif
    std::atomic<bool> done{false};
};
struct Database {
    sqlite3 *db = nullptr;
    std::mutex mutex;
    std::condition_variable cv;
    std::deque<std::shared_ptr<Job>> queue;
    bool stopping = false;
    std::thread worker;
    ~Database() {
        { std::lock_guard<std::mutex> lock(mutex); stopping = true; }
        cv.notify_one();
        if (worker.joinable()) worker.join();
        if (db) sqlite3_close_v2(db);
    }
};
struct Handle { Database *db; };
using JobHandle = std::shared_ptr<Job>;
constexpr const char *DB_MT = "web_native.db";
constexpr const char *JOB_MT = "web_native.job";
char null_marker;
void fail(sqlite3 *db) { throw std::runtime_error(sqlite3_errmsg(db)); }
void run_sql(Database &d, Job &j) {
    sqlite3_stmt *raw = nullptr;
    const char *tail = nullptr;
    int rc = sqlite3_prepare_v2(d.db, j.a.data(), static_cast<int>(j.a.size()), &raw, &tail);
    std::unique_ptr<sqlite3_stmt, decltype(&sqlite3_finalize)> stmt(raw, sqlite3_finalize);
    if (rc != SQLITE_OK) fail(d.db);
    if (!raw) throw std::runtime_error("empty SQL");
    while (tail < j.a.data() + j.a.size() && (*tail == ' ' || *tail == '\n' || *tail == '\r' || *tail == '\t')) ++tail;
    if (tail != j.a.data() + j.a.size()) throw std::runtime_error("only one SQL statement is allowed");
    if (sqlite3_bind_parameter_count(raw) != static_cast<int>(j.params.size()))
        throw std::runtime_error("SQL parameter count mismatch");
    for (size_t k = 0; k < j.params.size(); ++k) {
        const auto &v = j.params[k]; int i = static_cast<int>(k + 1);
        if (std::holds_alternative<std::monostate>(v)) rc = sqlite3_bind_null(raw, i);
        else if (auto p = std::get_if<int64_t>(&v)) rc = sqlite3_bind_int64(raw, i, *p);
        else if (auto p = std::get_if<double>(&v)) rc = sqlite3_bind_double(raw, i, *p);
        else if (auto p = std::get_if<bool>(&v)) rc = sqlite3_bind_int(raw, i, *p);
        else { const auto &s = std::get<std::string>(v); rc = sqlite3_bind_text(raw, i, s.data(), static_cast<int>(s.size()), SQLITE_TRANSIENT); }
        if (rc != SQLITE_OK) fail(d.db);
    }
    const bool time_commit = j.timing && j.a == "COMMIT";
    const auto before_commit = time_commit ? Clock::now() : Clock::time_point{};
    while ((rc = sqlite3_step(raw)) == SQLITE_ROW) {
        if (j.op != "query") continue;
        Row row;
        for (int i = 0; i < sqlite3_column_count(raw); ++i) {
            Value v;
            switch (sqlite3_column_type(raw, i)) {
                case SQLITE_INTEGER: v = static_cast<int64_t>(sqlite3_column_int64(raw, i)); break;
                case SQLITE_FLOAT: v = sqlite3_column_double(raw, i); break;
                case SQLITE_TEXT: case SQLITE_BLOB: {
                    const auto *p = static_cast<const char *>(sqlite3_column_blob(raw, i));
                    int n = sqlite3_column_bytes(raw, i);
                    v = std::string(p ? p : "", n); break;
                }
                default: break;
            }
            row.emplace_back(sqlite3_column_name(raw, i), std::move(v));
        }
        j.rows.push_back(std::move(row));
    }
    if (time_commit) j.timing->commit_step_ms = milliseconds(Clock::now() - before_commit);
    if (rc != SQLITE_DONE) fail(d.db);
    j.changes = sqlite3_changes64(d.db);
    j.id = sqlite3_last_insert_rowid(d.db);
}
void run_job(Database &d, Job &j) {
    if (j.op == "query" || j.op == "exec") run_sql(d, j);
    else if (j.op == "hash") {
        char out[crypto_pwhash_STRBYTES];
        if (crypto_pwhash_str_alg(out, j.a.data(), j.a.size(), crypto_pwhash_OPSLIMIT_INTERACTIVE,
                crypto_pwhash_MEMLIMIT_INTERACTIVE, crypto_pwhash_ALG_ARGON2ID13) != 0)
            throw std::runtime_error("password hashing failed");
        j.result = std::string(out); sodium_memzero(out, sizeof(out));
    } else if (j.op == "verify") {
        j.result = j.a.find('\0') == std::string::npos &&
            crypto_pwhash_str_verify(j.a.c_str(), j.b.data(), j.b.size()) == 0;
    } else if (j.op == "random") {
        std::string bytes(static_cast<size_t>(j.id), '\0');
        randombytes_buf(bytes.data(), bytes.size());
        std::string hex(bytes.size() * 2 + 1, '\0');
        sodium_bin2hex(hex.data(), hex.size(), reinterpret_cast<const unsigned char *>(bytes.data()), bytes.size());
        hex.pop_back(); sodium_memzero(bytes.data(), bytes.size()); j.result = std::move(hex);
    }
}
void worker(Database *d) {
    for (;;) {
        std::shared_ptr<Job> j;
        {
            std::unique_lock<std::mutex> lock(d->mutex);
            d->cv.wait(lock, [&] { return d->stopping || !d->queue.empty(); });
            if (d->queue.empty() && d->stopping) return;
            j = std::move(d->queue.front()); d->queue.pop_front();
            if (j->timing) j->timing->started = Clock::now();
        }
        try { run_job(*d, *j); }
        catch (const std::exception &e) { j->error = e.what(); }
        catch (...) { j->error = "native operation failed"; }
        if (j->op == "hash") sodium_memzero(j->a.data(), j->a.size());
        if (j->op == "verify") sodium_memzero(j->b.data(), j->b.size());
#ifdef WEB_SQLITE_NOTIFIER
        {
            std::lock_guard<std::mutex> lock(j->completion);
#endif
            if (j->timing) j->timing->finished = Clock::now();
            j->done.store(true, std::memory_order_release);
#ifdef WEB_SQLITE_NOTIFIER
        }
        // Registration stops once done is published. A retained producer
        // remains valid even if Lua has already cancelled the waiter.
        if (j->notifier.context) j->notifier.signal(j->notifier.context);
#endif
    }
}
int db_gc(lua_State *L) {
    auto *h = static_cast<Handle *>(luaL_checkudata(L, 1, DB_MT));
    delete h->db; h->db = nullptr; return 0;
}
int job_gc(lua_State *L) {
    static_cast<JobHandle *>(luaL_checkudata(L, 1, JOB_MT))->~JobHandle(); return 0;
}
int open_db(lua_State *L) {
    size_t len; const char *path = luaL_checklstring(L, 1, &len);
    if (std::memchr(path, 0, len)) return luaL_error(L, "invalid database path");
    try {
        auto d = std::make_unique<Database>();
        if (sqlite3_open_v2(path, &d->db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nullptr) != SQLITE_OK)
            fail(d->db);
        sqlite3_busy_timeout(d->db, 1000);
        auto pragma = [&](const char *sql) {
            if (sqlite3_exec(d->db, sql, nullptr, nullptr, nullptr) != SQLITE_OK) fail(d->db);
        };
        pragma("PRAGMA foreign_keys=ON");
        pragma("PRAGMA journal_mode=WAL");
        d->worker = std::thread(worker, d.get());
        auto *h = static_cast<Handle *>(lua_newuserdatauv(L, sizeof(Handle), 0));
        h->db = d.release(); luaL_setmetatable(L, DB_MT); return 1;
    } catch (const std::exception &e) { lua_pushstring(L, e.what()); }
    return lua_error(L);
}
Value read_value(lua_State *L, int index) {
    switch (lua_type(L, index)) {
        case LUA_TNIL: return {};
        case LUA_TBOOLEAN: return lua_toboolean(L, index) != 0;
        case LUA_TNUMBER:
            if (lua_isinteger(L, index)) return static_cast<int64_t>(lua_tointeger(L, index));
            return static_cast<double>(lua_tonumber(L, index));
        case LUA_TSTRING: {
            size_t n; const char *s = lua_tolstring(L, index, &n); return std::string(s, n);
        }
        case LUA_TLIGHTUSERDATA:
            if (lua_touserdata(L, index) == &null_marker) return {};
            [[fallthrough]];
        default: throw std::runtime_error("unsupported SQL parameter type");
    }
}
int submit(lua_State *L) {
    auto *h = static_cast<Handle *>(luaL_checkudata(L, 1, DB_MT));
    const char *op = luaL_checkstring(L, 2);
    if (!h->db) return luaL_error(L, "database closed");
    try {
        auto j = std::make_shared<Job>(); j->op = op;
        auto str = [&](int i) {
            if (lua_type(L, i) != LUA_TSTRING) throw std::runtime_error("expected string");
            size_t n; const char *p = lua_tolstring(L, i, &n); return std::string(p, n);
        };
        if (j->op == "query" || j->op == "exec") {
            if (lua_toboolean(L, 5)) {
                j->timing.emplace();
                j->timing->submitted = Clock::now();
            }
            j->a = str(3);
            if (!lua_isnoneornil(L, 4)) {
                if (!lua_istable(L, 4)) throw std::runtime_error("expected parameter array");
                size_t n = lua_rawlen(L, 4);
                for (size_t i = 1; i <= n; ++i) {
                    lua_rawgeti(L, 4, static_cast<lua_Integer>(i));
                    j->params.push_back(read_value(L, -1)); lua_pop(L, 1);
                }
            }
        } else if (j->op == "hash") j->a = str(3);
        else if (j->op == "verify") { j->a = str(3); j->b = str(4); }
        else if (j->op == "random") {
            if (!lua_isinteger(L, 3)) throw std::runtime_error("expected byte count");
            j->id = lua_tointeger(L, 3);
            if (j->id < 1 || j->id > 1024) throw std::runtime_error("invalid random byte count");
        } else throw std::runtime_error("unknown operation");
        {
            std::lock_guard<std::mutex> lock(h->db->mutex);
            if (h->db->stopping || h->db->queue.size() >= 64) throw std::runtime_error("database queue full or closed");
            if (j->timing) j->timing->enqueued = Clock::now();
            h->db->queue.push_back(j);
        }
        h->db->cv.notify_one();
        void *mem = lua_newuserdatauv(L, sizeof(JobHandle), 0);
        new (mem) JobHandle(std::move(j)); luaL_setmetatable(L, JOB_MT); return 1;
    } catch (const std::exception &e) { lua_pushstring(L, e.what()); }
    return lua_error(L);
}
void push_value(lua_State *L, const Value &v) {
    if (auto p = std::get_if<int64_t>(&v)) lua_pushinteger(L, *p);
    else if (auto p = std::get_if<double>(&v)) lua_pushnumber(L, *p);
    else if (auto p = std::get_if<std::string>(&v)) lua_pushlstring(L, p->data(), p->size());
    else if (auto p = std::get_if<bool>(&v)) lua_pushboolean(L, *p);
    else lua_pushlightuserdata(L, &null_marker);
}
int poll(lua_State *L) {
    auto &j = *static_cast<JobHandle *>(luaL_checkudata(L, 1, JOB_MT));
    if (!j->done.load(std::memory_order_acquire)) { lua_pushboolean(L, 0); return 1; }
    if (j->timing) j->timing->observed = Clock::now();
    lua_pushboolean(L, 1);
    if (!j->error.empty()) {
        lua_pushnil(L); lua_pushlstring(L, j->error.data(), j->error.size()); return 3;
    }
    if (j->op == "query") {
        lua_createtable(L, static_cast<int>(j->rows.size()), 0);
        int i = 0;
        for (const auto &row : j->rows) {
            lua_createtable(L, 0, static_cast<int>(row.size()));
            for (const auto &[key, v] : row) {
                lua_pushlstring(L, key.data(), key.size()); push_value(L, v); lua_rawset(L, -3);
            }
            lua_rawseti(L, -2, ++i);
        }
        return 2;
    }
    if (j->op == "exec") {
        lua_pushinteger(L, j->changes); lua_pushinteger(L, j->id); return 3;
    }
    push_value(L, j->result); return 2;
}
#ifdef WEB_SQLITE_NOTIFIER
int arm_wakeup(lua_State *L) {
    auto &job = *static_cast<JobHandle *>(luaL_checkudata(L, 1, JOB_MT));
    auto *producer = static_cast<cq_wakeup_producer_v1 *>(luaL_checkudata(L, 2, CQ_WAKEUP_PRODUCER_V1));
    luaL_argcheck(L, producer->context, 2, "producer closed");
    bool armed = false;
    {
        std::lock_guard<std::mutex> lock(job->completion);
        if (!job->done.load(std::memory_order_acquire)) {
            if (!job->notifier.context) {
                producer->retain(producer->context);
                job->notifier = *producer;
            }
            armed = true;
        }
    }
    lua_pushboolean(L, armed);
    return 1;
}
#endif
int sql_timing(lua_State *L) {
    auto &j = *static_cast<JobHandle *>(luaL_checkudata(L, 1, JOB_MT));
    if (!j->done.load(std::memory_order_acquire) || !j->timing) return 0;
    const auto &timing = *j->timing;
    if (timing.observed == Clock::time_point{}) return 0;
    lua_createtable(L, 0, 5);
    auto field = [&](const char *key, double value) {
        lua_pushnumber(L, value);
        lua_setfield(L, -2, key);
    };
    field("submission_ms", milliseconds(timing.enqueued - timing.submitted));
    field("worker_queue_ms", milliseconds(timing.started - timing.enqueued));
    field("worker_execution_ms", milliseconds(timing.finished - timing.started));
    field("lua_resume_ms", milliseconds(timing.observed - timing.finished));
    if (timing.commit_step_ms) field("sqlite_commit_step_ms", *timing.commit_step_ms);
    return 1;
}
int pause_thread(lua_State *) {
    std::this_thread::sleep_for(std::chrono::milliseconds(1)); return 0;
}
int push_sha256(lua_State *L, const unsigned char *bytes, size_t size) {
    unsigned char digest[crypto_hash_sha256_BYTES];
    char hex[sizeof(digest) * 2 + 1];
    crypto_hash_sha256(digest, bytes, size);
    sodium_bin2hex(hex, sizeof(hex), digest, sizeof(digest));
    sodium_memzero(digest, sizeof(digest));
    lua_pushlstring(L, hex, sizeof(hex) - 1);
    return 1;
}
int sha256(lua_State *L) {
    size_t size;
    const auto *bytes = reinterpret_cast<const unsigned char *>(luaL_checklstring(L, 1, &size));
    return push_sha256(L, bytes, size);
}
int key_digest(lua_State *L) {
    size_t size;
    const auto *secret = reinterpret_cast<const unsigned char *>(luaL_checklstring(L, 1, &size));
    if (size != 64) return luaL_error(L, "invalid API key secret length");
    return push_sha256(L, secret, size);
}
int key_matches(lua_State *L) {
    size_t secret_size, digest_size;
    const auto *secret = reinterpret_cast<const unsigned char *>(luaL_checklstring(L, 1, &secret_size));
    const char *expected = luaL_checklstring(L, 2, &digest_size);
    if (secret_size != 64 || digest_size != crypto_hash_sha256_BYTES * 2) {
        lua_pushboolean(L, false);
        return 1;
    }
    unsigned char digest[crypto_hash_sha256_BYTES];
    char hex[sizeof(digest) * 2 + 1];
    crypto_hash_sha256(digest, secret, secret_size);
    sodium_bin2hex(hex, sizeof(hex), digest, sizeof(digest));
    lua_pushboolean(L, sodium_memcmp(hex, expected, digest_size) == 0);
    sodium_memzero(digest, sizeof(digest));
    sodium_memzero(hex, sizeof(hex));
    return 1;
}
// Static resources are registered at startup from trusted application paths.
// Refuse links in the path. Never resolve a request URL on the filesystem.
int resource(lua_State *L) {
    namespace fs = std::filesystem;
    size_t size;
    const char *name = luaL_checklstring(L, 1, &size);
    if (std::memchr(name, 0, size)) return luaL_error(L, "invalid resource name");
    try {
        const fs::path relative(name);
        if (relative.has_root_path()) throw std::runtime_error("absolute path");
        fs::path file;
        for (const auto &part : relative) {
            if (part == "." || part == ".." || part.empty()) throw std::runtime_error("invalid segment");
            file /= part;
            if (fs::is_symlink(fs::symlink_status(file))) throw std::runtime_error("symbolic link");
        }
        if (!fs::is_regular_file(file)) throw std::runtime_error("expected file");
        const auto bytes = fs::file_size(file);
        if (bytes > 4 * 1024 * 1024) throw std::runtime_error("resource too large");
        std::ifstream stream(file, std::ios::binary);
        std::string result(static_cast<size_t>(bytes), char{});
        if (!stream.read(result.data(), static_cast<std::streamsize>(bytes)))
            throw std::runtime_error("read failed");
        lua_pushlstring(L, result.data(), result.size());
        return 1;
    } catch (const std::exception &) {
        lua_pushliteral(L, "invalid application resource");
    }
    return lua_error(L);
}

const luaL_Reg functions[] = {{"resource", resource}, {"pause", pause_thread}, {"open", open_db},
    {"submit", submit}, {"poll", poll},
#ifdef WEB_SQLITE_NOTIFIER
    {"arm_wakeup", arm_wakeup},
#endif
    {"sql_timing", sql_timing},
    {"close", db_gc}, {"key_digest", key_digest},
    {"key_matches", key_matches}, {"sha256", sha256}, {nullptr, nullptr}};
}
#if defined(_WIN32)
#define WEB_EXPORT __declspec(dllexport)
#else
#define WEB_EXPORT __attribute__((visibility("default")))
#endif
extern "C" WEB_EXPORT int luaopen_web_native(lua_State *L) {
    if (sodium_init() < 0) return luaL_error(L, "libsodium initialization failed");
    luaL_newmetatable(L, DB_MT); lua_pushcfunction(L, db_gc); lua_setfield(L, -2, "__gc"); lua_pop(L, 1);
    luaL_newmetatable(L, JOB_MT); lua_pushcfunction(L, job_gc); lua_setfield(L, -2, "__gc"); lua_pop(L, 1);
    luaL_newlib(L, functions); lua_pushlightuserdata(L, &null_marker); lua_setfield(L, -2, "null"); return 1;
}
