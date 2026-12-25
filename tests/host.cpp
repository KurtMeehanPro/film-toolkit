// SPDX-License-Identifier: GPL-3.0-only
#include <film_toolkit/film.hpp>
#include <cassert>
#include <iostream>

int main() {
    using namespace film_toolkit;
    std::vector<float> vertices={1,2,3};
    std::vector<uint32_t> indices={0,1,2};
    float offsets[2]={1,2}, uniforms[5]={};
    Job job{{48,32,25,5,2,{0,4}}, {batch(vertices,indices,offsets,2)},
            {uniforms,sizeof uniforms},"test"};
    validate(job,"run-01");
    assert(job.format.frameBytes()==2304);
    auto reject=[](auto test) {
        try { test(); } catch (const std::exception&) { return; }
        throw std::runtime_error("Invalid input accepted");
    };
    for(auto run:{"","..","/abs","a/b","x.y","-v","a b"})
        reject([&] {validate(job,run);});
    auto invalid=[&](auto edit) {
        auto copy=job;
        edit(copy);
        reject([&]{ validate(copy,"run-02"); });
    };
    invalid([](Job& j){j.format.frames=0;});
    invalid([](Job& j){j.format.width=47;});
    invalid([](Job& j){j.format.samples=3;});
    invalid([](Job& j){j.format.stills={1,1};});
    invalid([](Job& j){j.format.stills={5};});
    invalid([](Job& j){j.format.height=30; j.prepareColor=true;});
    invalid([](Job& j){j.uniforms.size--;});
    invalid([](Job& j){j.draws[0].count=0;});
    invalid([](Job& j){j.draws[0].indices.size--;});
    indices[2]=3;
    reject([&]{batch(vertices,indices,offsets,2);});
    std::cout<<"PASS host format, run, batch and uniform validation (17 rejections)\n";
}
