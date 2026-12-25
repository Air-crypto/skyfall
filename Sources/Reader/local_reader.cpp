// Private, stateless text generation only. No network, tools, user filenames,
// terminal commands or model-selected functions. Receives UTF-8 over stdin.
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <ggml-backend.h>
#include <llama.h>
#include <mach-o/dyld.h>
#include <poll.h>
#include <string>
#include <unistd.h>
#include <vector>
namespace fs = std::filesystem;
static void silent(enum ggml_log_level, const char *, void *) {}
static bool recv_bytes(void *where, size_t length) {
    auto p = static_cast<char *>(where);
    while (length) {
        pollfd fd{0, POLLIN, 0};
        if (poll(&fd, 1, 180000) <= 0)
            return false;
        ssize_t n = read(0, p, length);
        if (n < 1)
            return false;
        length -= n;
        p += n;
    }
    return true;
}
static bool send_text(const std::string &s) {
    uint32_t n = (uint32_t)s.size();
    return fwrite(&n, sizeof n, 1, stdout) == 1 && fwrite(s.data(), 1, s.size(), stdout) == s.size() &&
           fflush(stdout) == 0;
}
static bool add(std::vector<llama_token> &tokens, const llama_vocab *vocab, const std::string &s,
                bool special) {
    size_t start = tokens.size();
    tokens.resize(start + s.size() + 8);
    int n = llama_tokenize(vocab, s.data(), (int)s.size(), tokens.data() + start,
                           (int)(tokens.size() - start), false, special);
    if (n < 0)
        return false;
    tokens.resize(start + n);
    return true;
}
static std::string ask(llama_context *ctx, const llama_vocab *vocab, const std::string &system,
                       const std::string &question, int output) {
    std::vector<llama_token> ids;
    llama_memory_clear(llama_get_memory(ctx), true);
    if (!add(ids, vocab, "<|im_start|>system\n", true) || !add(ids, vocab, system, false) ||
        !add(ids, vocab, "<|im_end|>\n<|im_start|>user\n", true) || !add(ids, vocab, question, false) ||
        !add(ids, vocab, "<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n", true) ||
        ids.empty() || ids.size() + output + 8 >= llama_n_ctx(ctx))
        return {};
    for (size_t i = 0; i < ids.size(); i += 512) {
        int32_t n = (int32_t)std::min<size_t>(512, ids.size() - i);
        if (llama_decode(ctx, llama_batch_get_one(ids.data() + i, n)))
            return {};
    }
    auto sampler = llama_sampler_init_greedy();
    if (!sampler)
        return {};
    std::string text;
    bool finished = false;
    for (int i = 0; i < output; i++) {
        llama_token x = llama_sampler_sample(sampler, ctx, -1);
        if (llama_vocab_is_eog(vocab, x)) {
            finished = true;
            break;
        }
        char b[1024];
        int n = llama_token_to_piece(vocab, x, b, sizeof b, 0, false);
        if (n < 0 || n > (int)sizeof b || text.size() + n > 12000)
            break;
        text.append(b, n);
        if (llama_decode(ctx, llama_batch_get_one(&x, 1)))
            break;
    }
    llama_sampler_free(sampler);
    llama_memory_clear(llama_get_memory(ctx), true);
    // Truncated answers aren't safe to present as complete.
    return finished ? text : std::string{};
}
int main(int argc, char **argv) {
    if (argc != 2)
        return 2;
    char exe[4096];
    uint32_t sz = sizeof exe;
    if (_NSGetExecutablePath(exe, &sz) != 0)
        return 3;
    auto folder = fs::canonical(exe).parent_path();
    llama_log_set(silent, nullptr);
    if (!ggml_backend_load((folder / "libggml-local-cpu.so").c_str()))
        return 4;
    ggml_backend_load((folder / "libggml-blas.so").c_str());
    auto metal = ggml_backend_load((folder / "libggml-metal.so").c_str());
    llama_backend_init();
    auto mp = llama_model_default_params();
    mp.n_gpu_layers = metal ? 1000 : 0;
    auto model = llama_model_load_from_file(argv[1], mp);
    if (!model)
        return 5;
    const auto *vocab = llama_model_get_vocab(model);
    auto cp = llama_context_default_params();
    cp.n_ctx = 8192;
    cp.n_batch = 512;
    cp.n_ubatch = 512;
    cp.n_threads = 5;
    cp.n_threads_batch = 6;
    auto ctx = llama_init_from_model(model, cp);
    if (!ctx)
        return 6;
    while (true) {
        uint32_t sizes[3];
        if (!recv_bytes(sizes, sizeof sizes) || sizes[0] > 5000 || sizes[1] > 36000 || sizes[2] > 600 ||
            sizes[2] < 1)
            break;
        std::string system(sizes[0], '\0'), question(sizes[1], '\0');
        if (!recv_bytes(system.data(), system.size()) || !recv_bytes(question.data(), question.size()))
            break;
        if (!send_text(ask(ctx, vocab, system, question, sizes[2])))
            break;
    }
    llama_free(ctx);
    llama_model_free(model);
    llama_backend_free();
    return 0;
}
