//! Night Watch as one window draws it.

use crate::gpu::Gpu;
use crate::model::Model;
use crate::options::Options;
use bytemuck::{Pod, Zeroable};

/// The time between frames, in seconds.
pub const STEP: f32 = 1.0 / 60.0;
/// How long the picture takes to fade once its time is up.
const FADE_OUT: f32 = 20.0;
/// A map of the moon, from NASA's Lunar Reconnaissance Orbiter, as 8 bit grey. See the README.
static MOON: &[u8] = include_bytes!("../assets/moon.png");

#[repr(C)]
#[derive(Clone, Copy, Pod, Zeroable)]
struct Uniforms {
    res: [f32; 2],
    time: f32,
    fade: f32,
    seed: f32,
    main_screen: f32,
    offset: [f32; 2],
    scale: f32,
    world: f32,
    pace: f32,
    /// The saver's own two settings, in the order the shader names them.
    first: f32,
    second: f32,
    _pad: f32,
}

/// Where a screen sits in the picture that all of them share.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Place {
    /// Its centre from the main screen's, in main screen heights, y up.
    pub offset: [f32; 2],
    /// Its height relative to the main screen's.
    pub scale: f32,
}

impl Place {
    pub const MAIN: Self = Self {
        offset: [0.0, 0.0],
        scale: 1.0,
    };
}

/// 1 while the picture shows, falling to 0 once it has had `dark_after` seconds, so that nothing
/// burns into the display. None means that it never goes dark.
pub fn brightness(seconds: f32, dark_after: Option<f32>) -> f32 {
    dark_after.map_or(1.0, |end| ((end - seconds) / FADE_OUT).clamp(0.0, 1.0))
}

/// The moon's map on the GPU, with every smaller size of it, so that the moon is not
/// speckled when it is small in the sky.
fn moon_map(gpu: &Gpu) -> wgpu::TextureView {
    let mut reader = png::Decoder::new(std::io::Cursor::new(MOON))
        .read_info()
        .expect("the moon map is a PNG");
    let mut level = vec![0; reader.output_buffer_size().expect("the moon map is small")];
    let frame = reader.next_frame(&mut level).expect("the moon map decodes");
    assert!(
        frame.color_type == png::ColorType::Grayscale && frame.bit_depth == png::BitDepth::Eight
    );
    let (width, height) = (frame.width, frame.height);
    let levels = width.max(height).ilog2() + 1;
    let texture = gpu.device.create_texture(&wgpu::TextureDescriptor {
        label: Some("moon"),
        size: wgpu::Extent3d {
            width,
            height,
            depth_or_array_layers: 1,
        },
        mip_level_count: levels,
        sample_count: 1,
        dimension: wgpu::TextureDimension::D2,
        format: wgpu::TextureFormat::R8Unorm,
        usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
        view_formats: &[],
        texture_binding_view_dimension: None,
    });
    let (mut w, mut h) = (width as usize, height as usize);
    for mip in 0..levels {
        gpu.queue.write_texture(
            wgpu::TexelCopyTextureInfo {
                texture: &texture,
                mip_level: mip,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            &level,
            wgpu::TexelCopyBufferLayout {
                offset: 0,
                bytes_per_row: Some(w as u32),
                rows_per_image: None,
            },
            wgpu::Extent3d {
                width: w as u32,
                height: h as u32,
                depth_or_array_layers: 1,
            },
        );
        // The next size down is the average of each square of four.
        let (nw, nh) = ((w / 2).max(1), (h / 2).max(1));
        let mut next = vec![0u8; nw * nh];
        for y in 0..nh {
            for x in 0..nw {
                let at = |dx: usize, dy: usize| {
                    u32::from(level[((y * 2 + dy).min(h - 1)) * w + (x * 2 + dx).min(w - 1)])
                };
                next[y * nw + x] = ((at(0, 0) + at(1, 0) + at(0, 1) + at(1, 1) + 2) / 4) as u8;
            }
        }
        (level, w, h) = (next, nw, nh);
    }
    texture.create_view(&Default::default())
}

pub struct Scene {
    pipeline: wgpu::RenderPipeline,
    uniforms: wgpu::Buffer,
    data: wgpu::Buffer,
    group: wgpu::BindGroup,
    model: Model,
    /// How far the model has been moved on, in seconds.
    moved: f32,
    seed: f32,
    world: f32,
    place: Place,
    pace: f32,
    first: f32,
    second: f32,
}

impl Scene {
    /// `aspect` is the screen's width over its height. Screens given the same `world` share it.
    pub fn new(
        gpu: &Gpu,
        options: &Options,
        format: wgpu::TextureFormat,
        aspect: f32,
        world: u64,
        place: Place,
    ) -> Self {
        // Different for each monitor, for whatever each one has to itself.
        let at = |v: f32| u64::from(v.to_bits());
        let seed = world ^ at(place.offset[0]) ^ at(place.offset[1]).rotate_left(21);
        let device = &gpu.device;
        let shader = device.create_shader_module(wgpu::include_wgsl!("nightwatch.wgsl"));
        let entry = |binding, ty| wgpu::BindGroupLayoutEntry {
            binding,
            visibility: wgpu::ShaderStages::FRAGMENT,
            ty,
            count: None,
        };
        let buffer_type = |ty| wgpu::BindingType::Buffer {
            ty,
            has_dynamic_offset: false,
            min_binding_size: None,
        };
        // Spelled out, so that a shader which ignores `data` still matches.
        let layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: None,
            entries: &[
                entry(0, buffer_type(wgpu::BufferBindingType::Uniform)),
                entry(
                    1,
                    buffer_type(wgpu::BufferBindingType::Storage { read_only: true }),
                ),
                entry(
                    2,
                    wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                ),
                entry(
                    3,
                    wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
                ),
            ],
        });
        let pipeline_layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: None,
            bind_group_layouts: &[Some(&layout)],
            immediate_size: 0,
        });
        let pipeline = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
            label: Some("night watch"),
            layout: Some(&pipeline_layout),
            vertex: wgpu::VertexState {
                module: &shader,
                entry_point: Some("vs"),
                compilation_options: Default::default(),
                buffers: &[],
            },
            primitive: Default::default(),
            depth_stencil: None,
            multisample: Default::default(),
            fragment: Some(wgpu::FragmentState {
                module: &shader,
                entry_point: Some("fs"),
                compilation_options: Default::default(),
                targets: &[Some(format.into())],
            }),
            multiview_mask: None,
            cache: None,
        });
        let buffer = |size: usize, usage| {
            device.create_buffer(&wgpu::BufferDescriptor {
                label: None,
                size: size as u64,
                usage: usage | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            })
        };
        let model = Model::new(options, aspect, seed);
        let uniforms = buffer(size_of::<Uniforms>(), wgpu::BufferUsages::UNIFORM);
        let data = buffer(size_of_val(model.data()), wgpu::BufferUsages::STORAGE);
        let moon = moon_map(gpu);
        // Round the moon the map wraps, and at its poles it stops.
        let sampler = device.create_sampler(&wgpu::SamplerDescriptor {
            address_mode_u: wgpu::AddressMode::Repeat,
            address_mode_v: wgpu::AddressMode::ClampToEdge,
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            mipmap_filter: wgpu::MipmapFilterMode::Linear,
            ..Default::default()
        });
        let group = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: None,
            layout: &layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: uniforms.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: data.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: wgpu::BindingResource::TextureView(&moon),
                },
                wgpu::BindGroupEntry {
                    binding: 3,
                    resource: wgpu::BindingResource::Sampler(&sampler),
                },
            ],
        });
        Self {
            pipeline,
            uniforms,
            data,
            group,
            model,
            moved: 0.0,
            seed: (seed % 997) as f32,
            world: (world % 997) as f32,
            place,
            pace: options.pace(),
            first: options.shooting_stars(),
            second: options.visitor(),
        }
    }

    /// Draws the moment `time` seconds in, at a brightness from 0 to 1.
    pub fn draw(
        &mut self,
        gpu: &Gpu,
        target: &wgpu::TextureView,
        (width, height): (u32, u32),
        time: f32,
        brightness: f32,
    ) {
        while brightness > 0.0 && self.moved + STEP / 2.0 < time {
            self.model.step(STEP);
            self.moved += STEP;
        }
        let uniforms = Uniforms {
            res: [width as f32, height as f32],
            time,
            fade: brightness,
            seed: self.seed,
            main_screen: f32::from(u8::from(self.place == Place::MAIN)),
            offset: self.place.offset,
            scale: self.place.scale,
            world: self.world,
            pace: self.pace,
            first: self.first,
            second: self.second,
            _pad: 0.0,
        };
        gpu.queue
            .write_buffer(&self.uniforms, 0, bytemuck::bytes_of(&uniforms));
        gpu.queue
            .write_buffer(&self.data, 0, bytemuck::cast_slice(self.model.data()));
        let mut encoder = gpu.device.create_command_encoder(&Default::default());
        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: None,
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: target,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                depth_stencil_attachment: None,
                timestamp_writes: None,
                occlusion_query_set: None,
                multiview_mask: None,
            });
            pass.set_pipeline(&self.pipeline);
            pass.set_bind_group(0, &self.group, &[]);
            // Once dark, the cleared black frame is all that is needed.
            if brightness > 0.0 {
                pass.draw(0..3, 0..1);
            }
        }
        gpu.queue.submit([encoder.finish()]);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn goes_dark_only_when_asked() {
        assert_eq!(brightness(0.0, Some(900.0)), 1.0);
        assert_eq!(brightness(890.0, Some(900.0)), 0.5);
        assert_eq!(brightness(1000.0, Some(900.0)), 0.0);
        assert_eq!(brightness(1e6, None), 1.0);
    }
}
