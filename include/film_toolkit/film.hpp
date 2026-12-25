// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include <cstddef>
#include <cstdint>
#include <stdexcept>
#include <string>
#include <type_traits>
#include <vector>

namespace film_toolkit {
struct Format {
    int width, height, fps, frames, samples;
    std::vector<int> stills;
    size_t frameBytes() const { return size_t(width)*height*3/2; }
};

struct Bytes { const void* data; size_t size; };
struct Batch {
    Bytes vertices, indices, instances;
    size_t count;
};

// Borrowed arrays. Keep the source objects alive through render().
template<class Vertex, class Instance>
Batch batch(const std::vector<Vertex>& vertices, const std::vector<uint32_t>& indices,
            const Instance* instances, size_t count) {
    static_assert(std::is_trivially_copyable_v<Vertex> && std::is_trivially_copyable_v<Instance>);
    if (count>UINT32_MAX) throw std::invalid_argument("Too many instances");
    for (auto i:indices)
        if (i>=vertices.size()) throw std::invalid_argument("Index outside vertex buffer");
    return {{vertices.data(), vertices.size()*sizeof(Vertex)},
            {indices.data(), indices.size()*sizeof(uint32_t)},
            {instances, count*sizeof(Instance)},count};
}

struct Job {
    Format format;
    std::vector<Batch> draws;
    Bytes uniforms;  // One contiguous record per frame
    std::string shader;  // Project MSL followed by shaders/color.metal
    bool background=false;
    bool prepareColor=false;
};

void validate(const Job& job, const std::string& runName);  // No device access
void render(const Job& job, const std::string& runName);    // Reserved data/output/<runName>
} // namespace film_toolkit
