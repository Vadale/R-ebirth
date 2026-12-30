#!/usr/bin/env python3
"""Model-free regression of resize filters, CPU repacking, KV, embedding, grammar, projector, position and index code.

Linux and macOS Rust CI run this. Metal arithmetic is evaluated as C++ with
matching scalar types; this does not execute a GPU kernel or prove GPU support.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import resource
import subprocess

ROOT = Path(__file__).resolve().parents[2]


def segment(text, start, end):
    assert text.count(start) == 1, start
    a = text.index(start)
    return text[a:text.index(end, a)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--evidence', type=Path, required=True)
    parser.add_argument('--source-root', type=Path, default=ROOT)
    parser.add_argument('--cxx', default='clang++')
    args = parser.parse_args()
    out = args.evidence.resolve()
    out.mkdir(parents=True, exist_ok=False)
    vendor = args.source_root / 'rebirth/src/llama.cpp'
    state = {'status': 'running', 'commands': [], 'sources': {},
             'limits': 'Source-derived units, no model or GPU execution.'}

    def read(name):
        data = (vendor / name).read_bytes()
        state['sources'][name] = hashlib.sha256(data).hexdigest()
        return data.decode()

    def run(name, command, stack=False):
        def limits():
            resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
            if stack:
                resource.setrlimit(resource.RLIMIT_STACK, (2097152, 2097152))
        result = subprocess.run(command, capture_output=True, timeout=60,
                                preexec_fn=limits,
                                env=dict(os.environ, TMPDIR=str(out),
                                         ASAN_OPTIONS='abort_on_error=0',
                                         UBSAN_OPTIONS='halt_on_error=1:print_stacktrace=1'))
        (out / (name + '.stdout')).write_bytes(result.stdout)
        (out / (name + '.stderr')).write_bytes(result.stderr)
        state['commands'].append({'name': name, 'command': command,
                                  'exit_code': result.returncode})
        (out / 'result.json').write_text(json.dumps(state, indent=2) + '\n')
        if result.returncode:
            raise RuntimeError(f'{name} failed; see retained stderr (exit {result.returncode})')
        return result

    try:
        cpu = read('ggml/src/ggml-cpu/repack.cpp')
        packers = [
            segment(cpu, 'static block_q2_Kx8 make_block_q2_Kx8(', 'static block_q2_Kx16 '),
            segment(cpu, 'static block_q4_Kx8 make_block_q4_Kx8(', 'static block_q4_Kx16 '),
            segment(cpu, 'static block_q8_0x4 make_block_q8_0x4(', 'static block_q4_0x4 '),
            segment(cpu, 'static block_q4_0x4 make_block_q4_0x4(', 'static block_q4_0x16 '),
            segment(cpu, 'struct repack_layout {', 'static int repack_q4_K_to_q4_K_16_bl('),
            segment(cpu, 'template<class Block, class Packed, Packed (*MakeBlock)',
                    'static int repack_q2_K_to_q2_K_16_bl('),
            segment(cpu, 'static int repack_q5_K_to_q5_K_8_bl(', 'static block_q8_0x16 '),
            segment(cpu, 'static int repack_q4_0_to_q4_0_4_bl(', '// Validate the full shape'),
            segment(cpu, 'static block_iq4_nlx4 make_block_iq4_nlx4(', 'static block_iq4_nlx16 '),
            segment(cpu, 'static block_mxfp4x4 make_block_mxfp4x4(', 'namespace ggml::cpu::repack {'),
        ]
        select = [segment(cpu, 'if (cur->type == GGML_TYPE_' + fmt + ') {',
                          'if (ggml_cpu_has_riscv_v())') + '}'
                  for fmt in ('Q2_K', 'Q4_K', 'Q8_0', 'Q4_0', 'IQ4_NL')]
        select.append(segment(cpu, 'if (cur->type == GGML_TYPE_MXFP4) {',
                              '} else if (cur->type == GGML_TYPE_Q8_0)') + '}')
        select.append(segment(cpu, 'if (cur->type == GGML_TYPE_Q5_K) {',
                              '} else if (cur->type == GGML_TYPE_IQ4_NL)') + '}')
        unit = Path(__file__).with_name('repack.cpp').read_text()
        assert unit.count('// @PACKERS@') == unit.count('// @SELECT@') == 1
        unit = unit.replace('// @PACKERS@', '\n'.join(packers)).replace('// @SELECT@', '\n'.join(select))
        (out / 'repack.cpp').write_text(unit)

        cache = read('src/llama-kv-cache.cpp')
        slots = segment(read('src/llama-kv-cache.h'), '    struct slot_info {', '    using slot_info_vec_t')
        builder = segment(cache, 'ggml_tensor * llama_kv_cache::build_input_v_idxs(',
                          'ggml_tensor * llama_kv_cache::build_input_k_rot(')
        writer = segment(cache, 'void llama_kv_cache::set_input_v_idxs(',
                         'void llama_kv_cache::set_input_k_shift(')
        graph = segment(read('src/llama-model.cpp'), 'ggml_cgraph * llama_model::build_graph(',
                        '    // add on pooling layer').split('{', 1)[1]
        kv = Path(__file__).with_name('kv.cpp').read_text()
        for marker, code in [('// @SLOTS@', slots), ('// @BUILD@', builder),
                             ('// @WRITE@', writer), ('// @GRAPH@', graph)]:
            assert kv.count(marker) == 1, marker
            kv = kv.replace(marker, code)
        (out / 'kv.cpp').write_text(kv)

        context = read('src/llama-context.cpp')
        encode = segment(context, 'int llama_context::encode(', 'int llama_context::decode(')
        outputs = segment(encode, 'auto * t_h_nextn =', '// TODO: hacky solution')
        decode = segment(context, 'int llama_context::decode(', 'uint32_t llama_context::output_reserve(')
        copy = segment(decode, '// extract token embeddings', '                    } break;')
        # Take the preflight between the T5 output selection and buffer sizing.
        reserve = segment(context, 'uint32_t llama_context::output_reserve(', '    size_t backend_float_count')
        reserve = reserve.split('\n    }\n', 1)[1]
        embedding = Path(__file__).with_name('embedding.cpp').read_text()
        for marker, code in [('// @ENCODER@', outputs), ('// @COPY@', copy), ('// @RESERVE@', reserve)]:
            assert embedding.count(marker) == 1, marker
            embedding = embedding.replace(marker, code)
        (out / 'embedding.cpp').write_text(embedding)

        grammar = read('src/llama-grammar.cpp')
        read('src/llama-grammar.h')
        helper = segment(grammar, 'static bool llama_grammar_is_end_of_sequence(',
                         'static bool llama_grammar_detect_left_recursion(')
        start = ('// checks the code point at depth of each candidate'
                 if '// checks the code point at depth of each candidate' in grammar
                 else 'llama_grammar_candidates llama_grammar_reject_candidates_for_stack(')
        candidates = segment(grammar, start, '\n////////////////////')
        preamble = r"""#include "llama-grammar.h"
#include <algorithm>
#include <numeric>
#include <set>
#include <cstdio>
#include <cstdlib>
#include <cassert>
extern "C" void ggml_abort(const char *, int, const char *, ...) { abort(); }
"""
        grammar_test = (Path(__file__).with_name('grammar.cpp')).read_text()
        (out / 'grammar.cpp').write_text(preamble + helper + candidates + grammar_test)

        image = read('tools/mtmd/mtmd-image.cpp')
        read('tools/mtmd/mtmd-image.h')
        resizer = segment(image, 'struct img_tool {', '\n};') + '\n};'
        resize = Path(__file__).with_name('resize.cpp').read_text()
        assert resize.count('// @RESIZE@') == 1
        (out / 'resize.cpp').write_text(resize.replace('// @RESIZE@', resizer))

        clip = read('tools/mtmd/clip.cpp')
        read('tools/mtmd/clip-impl.h')
        read('tools/mtmd/clip-model.h')
        # Exercise the loader's size guard without allocating a large vector.
        array = segment(clip, '    void get_arr_int(', '        output.resize(n);')
        _, bound = array.split('const size_t n = gguf_get_arr_n(ctx_gguf.get(), i);')
        mismatch = segment(clip, 'if (hparams.feature_layers.size() != hparams.proj_spatial_offsets.size())',
                           'get_u32(KEY_PROJ_SAMPLE_QUERY_SIDE')
        tensors = segment(clip, 'const auto projector_count = hparams.feature_layers.size();',
                          '                } break;')
        granite = Path(__file__).with_name('granite.cpp').read_text()
        for token, code in [('BOUND', bound), ('MISMATCH', mismatch), ('TENSORS', tensors)]:
            marker = f'// @{token}@'
            assert granite.count(marker) == 1, marker
            granite = granite.replace(marker, code)
        (out / 'granite.cpp').write_text(granite)

        start = 'const clip_image_f32_batch & imgs = *params->imgs;'
        admission = segment(clip, start, '// [QWEN_VIDEO] for video models')[len(start):]
        upload = segment(clip, '// set input pixel values',
                         '} else if (params->gen_process != CLIP_GEN_PROCESS_GEN_WAV)') + '}'
        rgb = Path(__file__).with_name('rgb.cpp').read_text()
        for token, code in [('ADMISSION', admission), ('UPLOAD', upload)]:
            marker = f'// @{token}@'
            assert rgb.count(marker) == 1, marker
            rgb = rgb.replace(marker, code)
        (out / 'rgb.cpp').write_text(rgb)

        merge = segment(clip, 'ggml_tensor * clip_graph::build_patch_merge_permute(',
                        'static std::unique_ptr<clip_graph> clip_get_graph_builder(')
        fixture = Path(__file__).with_name('merge.cpp').read_text()
        assert fixture.count('// @MERGE@') == 1
        (out / 'merge.cpp').write_text(fixture.replace('// @MERGE@', merge))

        fused = segment(clip, 'cur = build_mm(layer.qkv_w, cur);', 'if (layer.q_norm) {')
        split = fused.split('}', 1)[1]  # after the optional bias
        fixture = Path(__file__).with_name('qkv.cpp').read_text()
        assert fixture.count('// @QKV@') == 1
        (out / 'qkv.cpp').write_text(fixture.replace('// @QKV@', split))

        builder = segment(clip, 'static std::unique_ptr<clip_graph> clip_get_graph_builder(',
                          'builder = std::make_unique<clip_graph_minicpmv4_6>')
        start = 'std::unique_ptr<clip_graph> builder;'
        grid = segment(builder, start, 'switch (ctx->proj_type())')[len(start):]
        preflight = builder.split('case PROJECTOR_TYPE_MINICPMV4_6:')[1].split('{', 1)[1]
        first = 'const clip_image_f32 & img = imgs.entries[0];'
        merged_grid = segment(builder, first, start)[len(first):]
        clip = clip[clip.index('// set inputs'):]
        stop = '        case PROJECTOR_TYPE_MIMOVL:'
        clip = clip[:clip.index(stop) + len(stop)]
        legacy = segment(clip, '        case PROJECTOR_TYPE_MINICPMV:',
                         '// inputs for resampler projector')
        legacy = legacy[legacy.index('{') + 1:]
        inputs = segment(clip, '        case PROJECTOR_TYPE_MINICPMV4_6:',
                         '        case PROJECTOR_TYPE_QWEN2VL:')
        inputs = inputs[inputs.index('{'):inputs.rindex('} break;') + 1]
        minicpm = Path(__file__).with_name('minicpm.cpp').read_text()
        for token, code in [('GRID', grid), ('PREFLIGHT', preflight),
                            ('LEGACY', legacy), ('INPUTS', inputs)]:
            marker = f'// @{token}@'
            assert minicpm.count(marker) == 1, marker
            minicpm = minicpm.replace(marker, code)
        (out / 'minicpm.cpp').write_text(minicpm)

        grids = Path(__file__).with_name('grids.cpp').read_text()
        assert grids.count('// @GRID@') == 1
        grids = grids.replace('// @GRID@', merged_grid)
        for tag, end, token in [('MINIMAX_M3', 'DOTS_OCR', 'MINIMAX'),
                                ('QWEN25VL', 'MIMOVL', 'WINDOW')]:
            block = segment(clip, '        case PROJECTOR_TYPE_' + tag + ':',
                            '        case PROJECTOR_TYPE_' + end + ':')
            block = block[block.index('{'):block.rindex('} break;') + 1]
            marker = f'// @{token}@'
            assert grids.count(marker) == 1, marker
            grids = grids.replace(marker, block)
        (out / 'grids.cpp').write_text(grids)

        image_parts = []
        for tag, end, name in [('QWEN2VL', 'STEP3VL', 'qwen'),
                               ('PADDLEOCR', 'MINIMAX_M3', 'paddle')]:
            block = segment(clip, '        case PROJECTOR_TYPE_' + tag + ':',
                            '        case PROJECTOR_TYPE_' + end + ':')
            block = block[block.index('            {'):block.rindex('} break;')+1]
            image_parts.append('std::vector<int> ' + name + '(int w,int h,int merge){\n'
                'struct{int n_merge;} hparams{merge};\n'
                'const int image_size_width=w,image_size_height=h,patch_size=1;\n'
                'const int num_patches=w*h,n_pos=num_patches;\n'
                'std::vector<int> result;\n'
                'auto set_input_i32=[&](const char *,const std::vector<int>&v){result=v;};\n'
                + block + '\nreturn result;}\n')
        window = segment(clip, '                const int mpow = merge_ratio * merge_ratio;',
                         '                set_input_i32("positions", positions);')
        image_parts.append('std::vector<int> windowed(int w,int h,const std::vector<int>&idx){\n'
            'const int merge_ratio=2, pw=w/2,ph=h/2,ipw=w,iph=h,num_patches=w*h,n_pos=w*h;\n'
            + window + '\nreturn positions;}\n')
        (out / 'image.cpp').write_text('#include <vector>\n#include <cassert>\n#include <cstdio>\n'
            + ''.join(image_parts) + Path(__file__).with_name('image.cpp').read_text())

        metal = read('ggml/src/ggml-metal/kernels/mul_mm.metal')
        impl = read('ggml/src/ggml-metal/ggml-metal-impl.h')
        structs = []
        for name in ['ggml_metal_kargs_mul_mm', 'ggml_metal_kargs_mul_mm_id']:
            end = impl.index('} ' + name + ';') + len('} ' + name + ';')
            structs.append(impl[impl.rfind('typedef struct {', 0, end):end])
        def line(pattern):
            found = re.findall(pattern, metal, re.M)
            assert len(found) == 1, pattern
            return found[0]
        i12 = line(r'^    (const (?:short|int) +i12 = \(id / args.ne20\);)$')
        idt = line(r'^        (const (?:short|int) +idt = id / args.ne20;)$')
        full = line(r'\(r0 \+ 32\*\(sgitg &  1\)\) \+ \\\n            ([^;]+);')
        edge = line(r'dst \+ r0 \+ ([^;]+);\n                device float4')
        store = line(r'C \+ 8\*\(i%4\) \+ ([^,]+), args.ne0, 0, false\);')
        moe = line(r'dst \+ r0 \+ ([^;]+);\n        device float4')
        metal_test = Path(__file__).with_name('metal.cpp').read_text()
        for token, value in [('I12',i12),('IDT',idt),('FULL',full),('EDGE',edge),
                             ('STORE',store),('MOE',moe)]:
            metal_test = metal_test.replace('@'+token+'@',value)
        (out/'metal.cpp').write_text('#include <cstdint>\n#include <cassert>\n#include <cstdio>\n'
                                    + '\n'.join(structs) + '\n' + metal_test)
        flags = ['-std=c++17','-O1','-g','-fsanitize=address,undefined',
                 '-fno-sanitize-recover=all','-fno-omit-frame-pointer']
        for name in ['resize','repack','kv','embedding','rgb','minicpm','grids','merge','qkv','granite','grammar','image','metal']:
            extra = ['-Werror=format', '-I'+str(vendor/'tools/mtmd')] if name in ('granite', 'minicpm', 'rgb', 'resize', 'grids', 'merge') else []
            if name == 'repack':
                extra = ['-I'+str(vendor/'ggml/src'), '-I'+str(vendor/'ggml/src/ggml-cpu')]
            run(name+'-compile',[args.cxx,*flags,'-I'+str(vendor/'src'),
                '-I'+str(vendor/'include'),'-I'+str(vendor/'ggml/include'),
                *extra,str(out/(name+'.cpp')),'-o',str(out/name)])
            run(name,[str(out/name)],stack=(name=='grammar'))
        state['status']='passed'
    except Exception as error:
        state['status']='failed'
        state['error']=str(error)
        raise
    finally:
        (out/'result.json').write_text(json.dumps(state,indent=2)+'\n')
    print('PASS CPU repacking, KV indices, encoder and decoder embedding copies, RGB staging, MiniCPM-V grids and window mask, projector index grids, patch merge layouts, fused QKV views, Granite projector formatting, grammar, image positions, resize filters and Metal arithmetic')


if __name__ == '__main__':
    main()
