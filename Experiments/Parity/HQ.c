// Offline HQ reference. This file is never linked into LumaDeck.
#include "HQ.h"
#include <libplacebo/renderer.h>
#include <libplacebo/shaders/custom.h>
#include <libplacebo/vulkan.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

enum { width = 1920, height = 1080, dstWidth = 3024, dstHeight = 1701 };
static pl_log log_handle;
static pl_vulkan vk;
static pl_renderer renderer;
static pl_tex y, uv, result;
static const struct pl_hook *hook;
static atomic_bool failed;
static bool first = true, features, mapping, shuffle, fixed, deband, up, down;

static void message(void *unused, enum pl_log_level level, const char *msg)
{
    (void)unused;
    if (level <= PL_LOG_ERR) failed = true;
    fprintf(stderr, "libplacebo: %s\n", msg);
}

static void pass(void *unused, const struct pl_render_info *info)
{
    (void)unused;
    const char *desc = info->pass->shader->description;
    if (!desc) return;
    if (first) fprintf(stderr, "HQ pass: %s\n", desc);
    features |= strstr(desc, "feature map 1") != NULL;
    mapping |= strstr(desc, "mapping 4_4") != NULL;
    shuffle |= strstr(desc, "aggregation") != NULL;
    deband |= strstr(desc, "debanding") != NULL;
    up |= strstr(desc, "ewa_lanczossharp") != NULL;
    down |= strstr(desc, "hermite") != NULL;
}

bool hq_begin(const void *shader, size_t length, bool fixed_peak)
{
    fixed = fixed_peak;
    log_handle = pl_log_create(PL_API_VER, pl_log_params(.log_cb = message, .log_level = PL_LOG_WARN));
    vk = pl_vulkan_create(log_handle, &pl_vulkan_default_params);
    if (!vk) return false;
    pl_gpu gpu = vk->gpu;
    renderer = pl_renderer_create(log_handle, gpu);
    hook = pl_mpv_user_shader_parse(gpu, shader, length);
    pl_fmt fy = pl_find_named_fmt(gpu, "r16"), fc = pl_find_named_fmt(gpu, "rg16");
    pl_fmt fo = pl_find_named_fmt(gpu, "rgba16");
    if (!renderer || !hook || !fy || !fc || !fo) return false;
    y = pl_tex_create(gpu, pl_tex_params(.w = width, .h = height, .format = fy,
        .sampleable = true, .host_writable = true));
    uv = pl_tex_create(gpu, pl_tex_params(.w = width/2, .h = height/2, .format = fc,
        .sampleable = true, .host_writable = true));
    result = pl_tex_create(gpu, pl_tex_params(.w = dstWidth, .h = dstHeight, .format = fo,
        .renderable = true, .blit_dst = true, .host_readable = true,
        .storable = !!(fo->caps & PL_FMT_CAP_STORABLE)));
    return y && uv && result && !failed;
}

static bool upload(void *luma, size_t lumaPitch, void *chroma, size_t uvPitch)
{
    pl_gpu gpu = vk->gpu;
    if (!pl_tex_upload(gpu, pl_tex_transfer_params(.tex = y, .row_pitch = lumaPitch, .ptr = luma)) ||
        !pl_tex_upload(gpu, pl_tex_transfer_params(.tex = uv, .row_pitch = uvPitch, .ptr = chroma))) return false;
    return !failed;
}

static bool render(void)
{
    struct pl_color_space color = pl_color_space_hdr10;
    // Both ends use identical mastering metadata, no panel-specific tone mapping.
    color.hdr = (struct pl_hdr_metadata){
        .prim = { .red = {0.708f,0.292f}, .green = {0.17f,0.797f},
                  .blue = {0.131f,0.046f}, .white = {0.3127f,0.329f} },
        .min_luma = 0.0001f, .max_luma = 1000, .max_cll = 1000, .max_fall = 400
    };
    struct pl_frame src = { .num_planes = 2, .color = color, .repr = pl_color_repr_uhdtv,
        .crop = {0,0,width,height}, .planes = {
            {.texture = y, .components = 1, .component_mapping = {0}},
            {.texture = uv, .components = 2, .component_mapping = {1,2}}} };
    src.repr.levels = PL_COLOR_LEVELS_LIMITED;
    src.repr.bits = (struct pl_bit_encoding){16,10,6};
    pl_frame_set_chroma_location(&src, PL_CHROMA_LEFT);
    struct pl_frame dst = { .num_planes = 1, .color = color, .repr = pl_color_repr_rgb,
        .crop = {0,0,dstWidth,dstHeight}, .planes = {
            {.texture = result, .components = 4, .component_mapping = {0,1,2,3}}} };
    struct pl_render_params params = pl_render_high_quality_params;
    params.frame_mixer = NULL;
    if (fixed) params.peak_detect_params = NULL;
    params.hooks = &hook;
    params.num_hooks = 1;
    params.info_callback = pass;
    features = mapping = shuffle = deband = up = down = false;
    if (!pl_render_image(renderer, &src, &dst, &params)) return false;
    first = false;
    return features && mapping && shuffle && deband && up && down && !failed;
}

bool hq_frame(void *luma, size_t lumaPitch, void *chroma, size_t uvPitch, void *rgba)
{
    return upload(luma, lumaPitch, chroma, uvPitch) && render() &&
        pl_tex_download(vk->gpu, pl_tex_transfer_params(.tex = result, .ptr = rgba)) && !failed;
}

// Separate the CPU-backed Vulkan upload from the render-to-finish interval.
// Neither of these entry points reads back the output.
bool hq_stage(void *luma, size_t lumaPitch, void *chroma, size_t uvPitch)
{
    if (!upload(luma, lumaPitch, chroma, uvPitch)) return false;
    pl_gpu_finish(vk->gpu);
    return !failed && !pl_gpu_is_failed(vk->gpu);
}

bool hq_render_ready(void)
{
    if (!render()) return false;
    pl_gpu_finish(vk->gpu);
    return !failed && !pl_gpu_is_failed(vk->gpu);
}

void hq_end(void)
{
    pl_gpu gpu = vk->gpu;
    pl_mpv_user_shader_destroy(&hook);
    pl_tex_destroy(gpu, &y);
    pl_tex_destroy(gpu, &uv);
    pl_tex_destroy(gpu, &result);
    pl_renderer_destroy(&renderer);
    pl_vulkan_destroy(&vk);
    pl_log_destroy(&log_handle);
}
