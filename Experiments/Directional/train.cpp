// Offline local regression on decoded synthetic luma. Run with prepare.sh.
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <stdexcept>
#include <string>
#include <vector>

namespace {
using namespace std;
using Half = _Float16;
constexpr int side = 7, features = 32, phases = 4;
constexpr int parameters = side * side * features;
using Atlas = array<Half, parameters * phases>;
using Quad = array<double, phases>;
using Image = vector<float>;
using Patch = array<float, 25>;

void require(bool ok, const string &why) {
    if (!ok) throw runtime_error(why);
}

Image readImage(const string &path, size_t count) {
    ifstream file(path, ios::binary | ios::ate);
    require(file && file.tellg() == streamoff(count * sizeof(Half)), "Missing or malformed " + path);
    file.seekg(0);
    vector<Half> data(count);
    file.read(reinterpret_cast<char *>(data.data()), count * sizeof(Half));
    require(file.good(), "Unable to read " + path);
    Image image(data.begin(), data.end());
    require(all_of(image.begin(), image.end(), [](float x){ return isfinite(x); }), "Nonfinite " + path);
    return image;
}

Patch gather(const Image &image, int width, int height, int x, int y) {
    Patch p;
    for (int i = 0; i < 25; ++i) {
        int sx = clamp(x + i % 5 - 2, 0, width - 1);
        int sy = clamp(y + i / 5 - 2, 0, height - 1);
        p[i] = image[sy * width + sx];
    }
    return p;
}

struct Sample {
    float center;
    array<float, features> values;
    array<int, 4> nodes;
    array<float, 4> mix;

    explicit Sample(const Patch &p) : center(p[12]) {
        for (int i = 0; i < 24; ++i) values[i] = p[i + (i >= 12)] - center;
        for (int i = 0; i < 8; ++i) {
            int j = i + (i >= 4);
            values[i + 24] = abs(p[6 + 5 * (j / 3) + j % 3] - center);
        }
        // Double-angle coordinates of the local structure tensor. Every
        // sample contributes to the same four nodes used at inference.
        float aa = 0, ab = 0, bb = 0;
        for (int j : {6, 7, 11, 12}) {
            float a = p[j + 6] - p[j], b = p[j + 1] - p[j + 5];
            aa += a * a;
            ab += a * b;
            bb += b * b;
        }
        float u = clamp(3.f + 3.f * (2 * ab / (aa + bb + .01f)), 0.f, 6.f);
        float v = clamp(3.f + 3.f * ((aa - bb) / (aa + bb + .01f)), 0.f, 6.f);
        int x = min(int(u), side - 2), y = min(int(v), side - 2);
        int n = y * side + x;
        nodes = {n, n + 1, n + side, n + side + 1};
        u -= x;
        v -= y;
        mix = {(1 - u) * (1 - v), u * (1 - v), (1 - u) * v, u * v};
    }
};

// For each output phase, bilinear interpolation is the prior in bins with
// sparse data. The missing center weight is implicit in the differences.
double prior(int feature, int phase) {
    int dx = (phase & 1) ? 1 : -1, dy = (phase & 2) ? 5 : -5;
    int offset = feature + (feature >= 12) - 12;
    if (offset == dx || offset == dy) return 3.0 / 16;
    return offset == dx + dy ? 1.0 / 16 : 0;
}

Quad bilinear(const Sample &s) {
    Quad result;
    result.fill(s.center);
    for (int k = 0; k < 24; ++k)
        for (int q = 0; q < phases; ++q) result[q] += s.values[k] * prior(k, q);
    return result;
}

int address(int node, int feature, int phase) {
    return ((node / side * features + feature) * side + node % side) * phases + phase;
}

// Only neighboring nodes interact, so the upper triangular normal matrix
// fits in a narrow band. Solve all four right hand sides in a fixed order.
struct Fit {
    static constexpr int band = (side + 2) * features;
    vector<array<double, band>> upper = vector<array<double, band>>(parameters);
    vector<Quad> rhs = vector<Quad>(parameters);

    void add(const Sample &s, const Quad &target) {
        Quad error = bilinear(s);
        for (int q = 0; q < phases; ++q) error[q] = target[q] - error[q];
        double x[4][features];
        for (int a = 0; a < 4; ++a)
            for (int k = 0; k < features; ++k) x[a][k] = double(s.mix[a]) * s.values[k];

        for (int a = 0; a < 4; ++a) {
            for (int k = 0; k < features; ++k) {
                const double v = x[a][k];
                if (v == 0) continue;
                int i = s.nodes[a] * features + k;
                for (int q = 0; q < phases; ++q) rhs[i][q] += v * error[q];
                for (int b = a; b < 4; ++b) {
                    int offset = s.nodes[b] * features - i;
                    for (int j = b == a ? k : 0; j < features; ++j)
                        upper[i][offset + j] += v * x[b][j];
                }
            }
        }
    }

    Atlas solve() {
        // Ridge regularization on the correction to the bilinear prior.
        for (auto &row : upper) row[0] += 0.5;
        for (int i = 0; i < parameters; ++i) {
            auto &row = upper[i];
            int size = min(band, parameters - i);
            require(row[0] > 0 && isfinite(row[0]), "Invalid normal matrix");
            for (int j = 1; j < size; ++j) {
                double m = row[j] / row[0];
                if (m == 0) continue;
                for (int k = j; k < size; ++k) upper[i + j][k - j] -= m * row[k];
                for (int q = 0; q < phases; ++q) rhs[i + j][q] -= m * rhs[i][q];
            }
        }
        Atlas table{};
        for (int i = parameters - 1; i >= 0; --i) {
            const auto &row = upper[i];
            for (int q = 0; q < phases; ++q) {
                for (int j = 1; j < min(band, parameters - i); ++j)
                    rhs[i][q] -= row[j] * rhs[i + j][q];
                rhs[i][q] /= row[0];
                double weight = rhs[i][q] + prior(i % features, q);
                require(isfinite(weight) && abs(weight) < 8, "Ill-conditioned filter");
                table[address(i / features, i % features, q)] = Half(weight);
            }
        }
        return table;
    }
};

// CPU reference including FP16 coefficient and output rounding. The Metal
// sampler may have different interpolation precision.
Quad predict(const Sample &s, const Atlas &table) {
    Quad result{};
    for (int q = 0; q < phases; ++q) {
        float value = s.center;
        for (int k = 0; k < features; ++k) {
            float w = 0;
            for (int i = 0; i < 4; ++i)
                w += s.mix[i] * float(table[address(s.nodes[i], k, q)]);
            value += s.values[k] * float(Half(w));
        }
        result[q] = float(Half(value));
    }
    return result;
}

struct Score {
    size_t count = 0;
    Quad squared{};
    double peak = 0, baseline = 0;

    void add(const Sample &s, const Atlas &table, const Quad &expected) {
        Quad actual = predict(s, table), linear = bilinear(s);
        ++count;
        for (int q = 0; q < phases; ++q) {
            double error = actual[q] - expected[q], base = linear[q] - expected[q];
            if (!isfinite(error)) throw runtime_error("Nonfinite prediction");
            squared[q] += error * error;
            baseline += base * base;
            peak = max(peak, abs(error));
        }
    }

    void merge(const Score &s) {
        count += s.count;
        for (int q = 0; q < phases; ++q) squared[q] += s.squared[q];
        peak = max(peak, s.peak);
        baseline += s.baseline;
    }

    void report(const string &name) const {
        double total = 0;
        for (double sum : squared) total += sum;
        printf("%s (%zu samples) RMSE %.7f, peak %.7f, bilinear RMSE %.7f, phase RMSE",
               name.c_str(), count * phases, sqrt(total / (count * phases)), peak,
               sqrt(baseline / (count * phases)));
        for (double sum : squared) printf(" %.7f", sqrt(sum / count));
        puts("");
    }
};

void selfTest() {
    Image pixels = {0.f, .25f, .5f, 1.f};
    Patch corner = gather(pixels, 2, 2, 0, 0);
    require(corner[0] == 0 && corner[4] == .25f && corner[20] == .5f && corner[24] == 1,
            "Clamp-to-edge mismatch");
    Sample s(corner);
    require(bilinear(s) == Quad{0, .0625, .125, .203125}, "Phase order mismatch");
    Fit fit;
    // Infer a known non-bilinear output and check all four atlas channels.
    for (int i = 0; i < 256; ++i) fit.add(s, Quad{.125, .25, .5, .75});
    Atlas atlas = fit.solve();
    Quad result = predict(s, atlas);
    for (int q = 0; q < phases; ++q)
        require(abs(result[q] - Quad{.125, .25, .5, .75}[q]) < .002, "Regression failed");
    Sample flat(gather({.625f}, 1, 1, 0, 0));
    require(predict(flat, atlas) == Quad{.625, .625, .625, .625}, "DC mismatch");
    // The same edge translated by one source pixel moves two output pixels.
    // No prior frame or absolute coordinates should enter reconstruction.
    Image bars(11 * 5), shifted(11 * 5);
    for (int i = 0; i < 55; ++i) {
        bars[i] = i % 11 >= 5;
        shifted[i] = i % 11 >= 6;
    }
    for (int x = 2; x < 8; ++x) {
        Sample a(gather(bars, 11, 5, x, 2)), b(gather(shifted, 11, 5, x + 1, 2));
        require(predict(a, atlas) == predict(b, atlas), "Translated edge mismatch");
    }
    Sample edge(gather(bars, 11, 5, 5, 2));
    require(edge.nodes[1] == 27 && edge.mix[1] > .98f, "Incorrect horizontal gradient");
    puts("Directional CPU checks passed for borders, phases, fitting, atlas lookup, DC and translation.");
}

void train() {
    constexpr int width = 256, height = 144;
    Fit fit;
    Atlas table{};
    Score held;
    for (int index = 0; index < 24; ++index) {
        if (index == 20) table = fit.solve();
        string id = to_string(1000 + index).substr(1);
        string path = ".build/tutor/" + id;
        Image source = readImage(path + ".y", width * height);
        Image output = readImage(path + ".x2", width * height * phases);
        require(all_of(source.begin(), source.end(), [](float y){ return y >= 0 && y <= 1; }),
                "Unnormalized input " + id);
        Score score;
        for (int y = 0; y < height; ++y) {
            for (int x = 0; x < width; ++x) {
                Sample s(gather(source, width, height, x, y));
                int p = 4 * y * width + 2 * x;
                Quad target = {output[p], output[p+1], output[p+2*width], output[p+2*width+1]};
                if (index < 20) fit.add(s, target);
                else score.add(s, table, target);
            }
        }
        if (index >= 20) {
            score.report(id);
            held.merge(score);
        }
    }
    held.report("Held-out CPU luma");
    const char *temporary = ".build/directional/filters.f16.tmp";
    ofstream file(temporary, ios::binary);
    file.write(reinterpret_cast<const char *>(table.data()), table.size() * sizeof(Half));
    file.close();
    require(file.good() && rename(temporary, ".build/directional/filters.f16") == 0, "Atlas write failed");
}
} // namespace

int main(int argc, char **argv) try {
    selfTest();
    if (argc == 1) train();
    else require(argc == 2 && string(argv[1]) == "--self-test", "Invalid arguments");
    return 0;
} catch (const exception &error) {
    fprintf(stderr, "Directional: %s\n", error.what());
    return 1;
}
