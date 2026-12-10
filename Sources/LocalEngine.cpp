#include "LocalEngine.h"
#include <llama/llama.h>
#include <algorithm>
#include <atomic>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

struct YDStop { std::atomic<bool> requested{false}; };
struct YDModel { llama_model *weights; llama_context *context; };

YDStop *yd_stop_create() { return new YDStop; }
void yd_stop_request(YDStop *stop) { stop->requested.store(true); }
void yd_stop_destroy(YDStop *stop) { delete stop; }
static bool stopped(void *flag) { return static_cast<YDStop *>(flag)->requested.load(); }

YDModel *yd_model_open(const char *path) {
    static std::once_flag once;
    std::call_once(once, [] {
        llama_log_set([](ggml_log_level, const char *, void *) {}, nullptr);
        llama_backend_init();
    });
    auto mp = llama_model_default_params();
    mp.n_gpu_layers = -1;
    llama_model *weights = llama_model_load_from_file(path, mp);
    if (!weights) return nullptr;
    auto cp = llama_context_default_params();
    cp.n_ctx = 6144;
    cp.n_batch = 384;
    cp.n_ubatch = 384;
    cp.n_threads = 4;
    cp.n_threads_batch = 4;
    auto *context = llama_init_from_model(weights, cp);
    if (!context) { llama_model_free(weights); return nullptr; }
    return new YDModel{weights, context};
}
void yd_model_close(YDModel *model) {
    if (!model) return;
    llama_free(model->context);
    llama_model_free(model->weights);
    delete model;
}

int yd_complete(YDModel *model, const char *prompt, const char *grammar, int max_tokens,
                YDStop *stop, char *output, int output_capacity) {
    if (stopped(stop)) return 1;
    auto *ctx = model->context;
    auto *vocab = llama_model_get_vocab(model->weights);
    const int bytes = static_cast<int>(std::strlen(prompt));
    std::vector<llama_token> tokens(bytes + 8);
    int count = llama_tokenize(vocab, prompt, bytes, tokens.data(), static_cast<int>(tokens.size()), false, true);
    if (count < 1 || count + max_tokens > static_cast<int>(llama_n_ctx(ctx))) return 2;
    llama_memory_clear(llama_get_memory(ctx), true);
    llama_set_abort_callback(ctx, stopped, stop);
    struct Reset { llama_context *ctx; ~Reset() { llama_set_abort_callback(ctx, nullptr, nullptr); } } reset{ctx};
    using Batch = std::unique_ptr<llama_batch_ext, decltype(&llama_batch_ext_free)>;
    Batch batch(llama_batch_ext_init(ctx), llama_batch_ext_free);
    if (!batch) return 3;
    auto decode = [&](const llama_token *input, int n, int position, bool output_last) {
        llama_batch_ext_clear(batch.get());
        for (int i = 0; i < n; ++i) {
            const int idx = llama_batch_ext_add_token(batch.get(), 0, input[i]);
            llama_pos pos = position + i;
            if (idx < 0 || !llama_batch_ext_set_pos(batch.get(), idx, &pos) ||
                !llama_batch_ext_set_output_logits(batch.get(), idx, output_last && i == n - 1)) return false;
        }
        return llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch.get()) == 0;
    };
    for (int p = 0; p < count;) {
        if (stopped(stop)) return 1;
        const int n = std::min<int>(llama_n_batch(ctx), count - p);
        if (!decode(tokens.data() + p, n, p, p + n == count)) return stopped(stop) ? 1 : 3;
        p += n;
    }
    using Sampler = std::unique_ptr<llama_sampler, decltype(&llama_sampler_free)>;
    Sampler sampler(llama_sampler_chain_init(llama_sampler_chain_default_params()), llama_sampler_free);
    if (*grammar) {
        auto *constraint = llama_sampler_init_grammar(vocab, grammar, "root");
        if (!constraint) return 3;
        llama_sampler_chain_add(sampler.get(), constraint);
    }
    llama_sampler_chain_add(sampler.get(), llama_sampler_init_greedy());
    std::string answer;
    for (int i = 0; i < max_tokens; ++i) {
        if (stopped(stop)) return 1;
        const llama_token token = llama_sampler_sample(sampler.get(), ctx, -1);
        if (llama_vocab_is_eog(vocab, token)) {
            if (answer.size() + 1 > static_cast<size_t>(output_capacity)) return 4;
            std::memcpy(output, answer.c_str(), answer.size() + 1);
            return 0;
        }
        std::vector<char> piece(128);
        int n = llama_token_to_piece(vocab, token, piece.data(), static_cast<int>(piece.size()), 0, false);
        if (n < 0) {
            piece.resize(-n);
            n = llama_token_to_piece(vocab, token, piece.data(), static_cast<int>(piece.size()), 0, false);
        }
        if (n < 0) return 3;
        answer.append(piece.data(), n);
        if (answer.size() + 1 > static_cast<size_t>(output_capacity)) return 4;
        if (!decode(&token, 1, count + i, true)) return stopped(stop) ? 1 : 3;
    }
    return 4;
}
