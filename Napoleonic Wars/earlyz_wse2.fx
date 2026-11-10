// The depth pre-pass for Napoleonic Wars.
//
// Two halves, and neither of them is new work. The stock half - the depth encoding, the
// parameter and technique names the engine looks up, the alpha test, the instancing path and
// the thirty-two bone array - is WSE2's own earlyz_wse2.fx, unchanged. The wind is this
// module's own, copied out of its mbsrc.fx as it stands there.
//
// WHY IT HAS TO EXIST. Since foliage was let into this pass, a plant is written here in
// whatever pose this file puts it in and drawn in whatever pose the frame puts it in, and the
// depth that the ambient occlusion, the sun shafts and the depth of field read is this one.
// The two poses have to be the same pose. WSE2's own file bends a plant by WSE2's wind, which
// is not the wind this module uses - so for this module the pre-pass needs the module's own
// expressions, and that is the whole of what this file adds.
//
// WHAT THE ENGINE DOES WITH IT. A record whose technique is called X is given a depth
// technique called earlyz_X, and the pre-pass draws with that instead of its own table. Only
// the records named at the bottom have one; everything else in this module, foliage included,
// keeps the depth it always had, because the engine would rather leave a plant out of the
// depth texture than write a pose it cannot match. The names it found are printed in the log
// as EARLYZ twins=, since a misspelt twin is otherwise silent.
//
// This file builds to earlyz_wse2.fxo and lives beside the module's mb_wse2_*.fxo. A module's
// own earlyZ.fxo, if one is ever shipped, still wins over it.

float4x4 matWorldViewProj;
float4x4 matViewProj;
float4x4 matWorldArray[32];
float far_clip;
float alpha_ref;

// The mesh transform, the eye, and the distance at which the module stops drawing its
// detail. None of these is about the wind: they are here for a twin that has to DROP a
// surface, because the frame drops it.
//
// The case is the billboard card of a tree. Its own vertex shader in mbsrc.fx throws the
// card behind the camera inside flora_detail_clip - the real tree is drawn there instead -
// and a depth pass that does not know this writes a flat still card straight through the
// swaying crown. Everything that reads the depth then takes the pixels of a moving leaf for
// the distance behind it: pale leaves that do not move, and no foliage key turns them off,
// because the card never needed the foliage exception to be in this pass at all.
//
// The threshold is copied from mbsrc.fx and fx_configuration.h and has to stay equal to it.
float4x4 matWorld;
float4 vCameraPos;
float flora_detail = 40.0f;

#define FLORA_DETAIL_FADE_MUL	(3.0f / 4.0f)
#define flora_detail_fade		(flora_detail * FLORA_DETAIL_FADE_MUL)
#define flora_detail_fade_inv	(flora_detail - flora_detail_fade)
#define flora_detail_clip		(max(0, flora_detail_fade - 20.0f))

// The wind, and nothing else here, needs these. WSE2's own wind parameters are deliberately
// absent: this module moves its plants by its own expressions, and ours would be a second
// source of motion for a module that already has one.
//
// vFloraWindStrength is the module's, set from its weather script with set_shader_param_float.
// The engine sends a script parameter to this effect as well as to the main one wherever both
// declare the name, and that is what lets the two passes bend a plant by the same number at
// the same moment. The default is the module's own, so a frame drawn before the script has
// spoken matches too.
float time_var;
float vFloraWindStrength = 0.14f;

float2 vWse2FoliageClip = {0.05f, 0.1f};

texture earlyz_alphatest_texture;

sampler earlyz_alphatest_sampler : register(s9) = sampler_state
{
	Texture = earlyz_alphatest_texture;
};

struct VS_OUTPUT_EARLYZ
{
	float4 Pos   : POSITION;
	float2 Tex0  : TEXCOORD0;
	float  Depth : TEXCOORD1;
};

// The billboard card's output: the plain one plus how far the module has faded it, which has to
// reach the pixel because that is where the frame decides the card's fate too.
struct VS_OUTPUT_EARLYZ_FADE
{
	float4 Pos   : POSITION;
	float2 Tex0  : TEXCOORD0;
	float  Depth : TEXCOORD1;
	float  Fade  : TEXCOORD2;
};

// Copied out of this module's mbsrc.fx and not adapted. If one of the two is ever touched
// the other has to be touched with it, or the silhouette and the plant part company.
float3 CalcFloraVertexAnimation(float2 Offset)
{
  const float displacementamp = 0.033f * -40.0f; //applying user-specified amplitude
  const float displacementfreq = 0.33f * 3.6f; //applying user-specified frequency
  const float displacementscale = 2.5f * (vFloraWindStrength * 0.129f); //applying user-specified scale 0.014 + 4 = 0.018
  
  const float grandwave = sin(time_var * 0.2f);
  
 // const float standardoffsetx = (vFloraWindStrength * 0.75f); // 0.1
 // const float standardoffsety = (standardoffsetx * 0.5f); 
  
  float3 wind = 0;

  // create wind X/Y displacement coefficients using world-space vertex positions
  wind.x += sin (Offset.x * displacementamp + time_var * displacementfreq) * displacementscale;
  wind.y += cos (Offset.y * (displacementamp * 0.5f) + time_var * displacementfreq) * (displacementscale * 0.5f);
  
  wind *= grandwave;
  
  wind.x -= displacementscale;
  wind.z += (wind.x * 0.5f);// * 0.8);
  wind.y -= (displacementscale * 0.5f);
  
  return wind;
}

float3 CalcFloraPineVertexAnimation(float3 Offset)
{  
  const float displacementamp = 0.033f * -40.0f; //applying user-specified amplitude
  const float displacementfreq = 0.33f * 3.6f; //applying user-specified frequency
  const float displacementscale = 2.5f * (vFloraWindStrength * 0.129f); //applying user-specified scale 0.014 + 4 = 0.018
  
  const float grandwave = sin(time_var * 0.2f);
  
 // const float standardoffsetx = (vFloraWindStrength * 0.75f); // 0.1
 // const float standardoffsety = (standardoffsetx * 0.5f); 
  
  float3 wind = 0;

  // create wind X/Y displacement coefficients using world-space vertex positions
  wind.x += sin ((Offset.z-(Offset.x * 2.0f)) * displacementamp + time_var * displacementfreq) * displacementscale;
  wind.y += cos (Offset.y * (displacementamp * 0.5f) + time_var * displacementfreq) * (displacementscale * 0.5f);
  
  wind *= grandwave;
  
  wind.x -= displacementscale;
  wind.z += (wind.x * 0.5f);// * 0.8);
  wind.y -= (displacementscale * 0.5f);
  
 // Offset.xyz += wind;
  return wind;//Offset.xyz;
}

// The grass wind, which the module writes inline inside vs_grass and vs_grass_no_shadow
// rather than as a function. Lifted line for line, in the module's order - and the order is
// not decoration here: wind.z is taken from wind.x AFTER the 0.20 has been added to it.
float3 CalcGrassVertexAnimation(float3 Offset)
{
	const float displacementfreq = 0.33 * 3.6; //applying user-specified frequency
	const float displacementscale = 5.0 * (vFloraWindStrength * 0.093); //applying user-specified scale  //0.013
	const float displacementamp = 0.033 * -14; //applying user-specified amplitude
	const float grandwave = sin(time_var * 0.2);

	float3 wind = 0;

	wind.x += sin (Offset.x * displacementamp + time_var * displacementfreq) * displacementscale;
	wind.y += cos (Offset.y * (displacementamp * 0.5) + time_var * displacementfreq) * (displacementscale * 0.5);

	wind.xy *= grandwave;

	wind.x += 0.20f;
	wind.z -= (wind.x);// * 0.8);
	wind.y += 0.10f;

	return wind;
}

float CalcPennonAnimation(float3 Offset)
{ 
  const float curtime = (time_var * 9);
  
  return float(sin(curtime+Offset.z+(Offset.y-Offset.x)) * (Offset.x * 0.33)); //sin(time_var+Offset.z+(Offset.y-Offset.x)) * 0.05
}

float CalcPennonVerticalAnimation(float3 Offset)
{ 
  const float curtime = (time_var * 9);
  
  return float(sin(curtime+Offset.z+(Offset.z-Offset.x))); //sin(time_var+Offset.z+(Offset.y-Offset.x)) * 0.05
}

float CalcFlagAnimation(float3 Offset)
{   
  const float curtime = (time_var * 4);
  
  return float(sin(curtime+Offset.z+(Offset.y-Offset.x)) * (Offset.x * 0.15)); //sin(time_var+Offset.z+(Offset.y-Offset.x)) * 0.05
}

float CalcCTFPennonAnimation(float3 Offset)
{   
  const float curtime = (time_var * 8);
  
  return float(sin(curtime+Offset.z+(Offset.y-Offset.x)) * (Offset.y * 0.3)); //sin(time_var+Offset.z+(Offset.y-Offset.x)) * 0.05
}

float3 CalcSailAnimation(float3 Offset)
{   
    const float grandwave = sin(time_var * 0.2f);
    const float curtime = (time_var * 2.5);
    float xmul = (Offset.x * (vFloraWindStrength * 0.08f)); // 0.01
    float value = (sin(curtime+Offset.z+(Offset.y-Offset.x)) * xmul);
    value *= grandwave;
    return float3(value,value,value);
}

float4x4 build_instance_frame_matrix(float3 vInstanceData0, float3 vInstanceData1, float3 vInstanceData2, float3 vInstanceData3)
{
	const float3 position = vInstanceData0.xyz;
	float3 frame_s = vInstanceData1;
	float3 frame_f = vInstanceData2;
	float3 frame_u = vInstanceData3;

	float4x4 matWorldOfInstance = { float4(frame_s.x, frame_f.x, frame_u.x, position.x),
									float4(frame_s.y, frame_f.y, frame_u.y, position.y),
									float4(frame_s.z, frame_f.z, frame_u.z, position.z),
									float4(0.0f, 0.0f, 0.0f, 1.0f) };

	return matWorldOfInstance;
}

VS_OUTPUT_EARLYZ vs_earlyz(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

// One twin per record, and they differ only in which corners of the card the module pins
// and by which expression it moves the rest. Written as a macro for that reason: thirteen
// copies of the same five lines would be thirteen chances for one of them to drift.
//
// The mask is the module's own condition on the texture coordinate, copied across
// unchanged, and the displacement is the module's own function. Object space, before the
// transform, because that is where the module adds it.
#define EARLYZ_MODULE_FLORA(name, mask, wind) \
	VS_OUTPUT_EARLYZ name(float4 vPosition : POSITION, float2 tc : TEXCOORD0) \
	{ \
		VS_OUTPUT_EARLYZ Out; \
		if (mask) \
		{ \
			vPosition.xyz += wind; \
		} \
		Out.Pos = mul(matWorldViewProj, vPosition); \
		Out.Depth = Out.Pos.z / far_clip; \
		Out.Tex0 = tc; \
		return Out; \
	}

EARLYZ_MODULE_FLORA(vs_earlyz_flora, true, CalcFloraVertexAnimation(vPosition.xy))
EARLYZ_MODULE_FLORA(vs_earlyz_flora_topmove, tc.y <= 0.25, CalcFloraVertexAnimation(vPosition.xy))
EARLYZ_MODULE_FLORA(vs_earlyz_flora_bottommove, tc.y >= 0.75, CalcFloraVertexAnimation(vPosition.xy))
EARLYZ_MODULE_FLORA(vs_earlyz_flora_leftmove, tc.x <= 0.75, CalcFloraVertexAnimation(vPosition.xy))
EARLYZ_MODULE_FLORA(vs_earlyz_flora_rightmove, tc.x >= 0.75, CalcFloraVertexAnimation(vPosition.xy))
EARLYZ_MODULE_FLORA(vs_earlyz_flora_topleftmove, (tc.y <= 0.25) || (tc.x <= 0.25), CalcFloraVertexAnimation(vPosition.xy))
EARLYZ_MODULE_FLORA(vs_earlyz_flora_toprightmove, (tc.y <= 0.25) || (tc.x >= 0.75), CalcFloraVertexAnimation(vPosition.xy))
EARLYZ_MODULE_FLORA(vs_earlyz_flora_topleftrightmove, (tc.y <= 0.25) || (tc.x <= 0.25) || (tc.x >= 0.75), CalcFloraVertexAnimation(vPosition.xy))
EARLYZ_MODULE_FLORA(vs_earlyz_flora_bottomleftmove, (tc.y >= 0.75) || (tc.x <= 0.25), CalcFloraVertexAnimation(vPosition.xy))
EARLYZ_MODULE_FLORA(vs_earlyz_flora_bottomrightmove, (tc.y >= 0.75) || (tc.x >= 0.75), CalcFloraVertexAnimation(vPosition.xy))
EARLYZ_MODULE_FLORA(vs_earlyz_flora_flowermove, (tc.x <= 0.41) || (tc.y >= 0.55) || (tc.x >= 0.65) || (tc.x <= 0.5 && tc.y <= 0.2), CalcFloraVertexAnimation(vPosition.xy))
EARLYZ_MODULE_FLORA(vs_earlyz_flora_sprucemove, (tc.y >= 0.60) || (tc.y >= 0.1 && tc.y <= 0.45) || (tc.y >= 0.45 && tc.x <= 0.85), CalcFloraPineVertexAnimation(vPosition.xyz))
EARLYZ_MODULE_FLORA(vs_earlyz_flora_oimleavesmove, (tc.y <= 0.1) || (tc.x >= 0.65) || (tc.y >= 0.3 && tc.y <= 0.5) || (tc.y >= 0.65 && tc.y <= 0.8) || ((tc.y >= 0.5 && tc.y <= 0.65) && ((tc.x >= 0.1 && tc.x <= 0.25) || (tc.x >= 0.5))) || ((tc.y >= 0.8) && (tc.x >= 0.15 && tc.x <= 0.43)), CalcFloraPineVertexAnimation(vPosition.xyz))
EARLYZ_MODULE_FLORA(vs_earlyz_grass, (tc.y <= 0.25) || (tc.y >= 0.5 && tc.y <= 0.75), CalcGrassVertexAnimation(vPosition.xyz))

VS_OUTPUT_EARLYZ vs_earlyz_pennon(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	const int flagwave_type = 1;

	if ( (flagwave_type > 0)
      && (flagwave_type != 3 || ((tc.y >= 0.07 && tc.y <= 0.93) || ((tc.y <= 0.07 || tc.y >= 0.93) && (tc.x >= 0.07 && tc.x <= 0.93))))
       )
    {
		vPosition.z += CalcPennonAnimation(vPosition.xyz);
	}

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

VS_OUTPUT_EARLYZ vs_earlyz_flag(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	const int flagwave_type = 2;

	if ( (flagwave_type > 0)
      && (flagwave_type != 3 || ((tc.y >= 0.07 && tc.y <= 0.93) || ((tc.y <= 0.07 || tc.y >= 0.93) && (tc.x >= 0.07 && tc.x <= 0.93))))
       )
    {
		vPosition.y += CalcFlagAnimation(vPosition.xyz);
	}

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

VS_OUTPUT_EARLYZ vs_earlyz_sail(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	const int flagwave_type = 3;

	if ( (flagwave_type > 0)
      && (flagwave_type != 3 || ((tc.y >= 0.07 && tc.y <= 0.93) || ((tc.y <= 0.07 || tc.y >= 0.93) && (tc.x >= 0.07 && tc.x <= 0.93))))
       )
    {
		vPosition.xyz += CalcSailAnimation(vPosition.xyz);
	}

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

VS_OUTPUT_EARLYZ vs_earlyz_ctf_pennon(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	const int flagwave_type = 4;

	if ( (flagwave_type > 0)
      && (flagwave_type != 3 || ((tc.y >= 0.07 && tc.y <= 0.93) || ((tc.y <= 0.07 || tc.y >= 0.93) && (tc.x >= 0.07 && tc.x <= 0.93))))
       )
    {
		vPosition.x += CalcCTFPennonAnimation(vPosition.xyz);
	}

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

VS_OUTPUT_EARLYZ vs_earlyz_pennon_vertical(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	const int flagwave_type = 5;

	if ( (flagwave_type > 0)
      && (flagwave_type != 3 || ((tc.y >= 0.07 && tc.y <= 0.93) || ((tc.y <= 0.07 || tc.y >= 0.93) && (tc.x >= 0.07 && tc.x <= 0.93))))
       )
    {
		vPosition.x += (CalcPennonVerticalAnimation(vPosition.xyz) * (tc.x * 0.6));
	}

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

VS_OUTPUT_EARLYZ vs_earlyz_instanced(float4 vPosition : POSITION, float2 tc : TEXCOORD0,
									 float3 vInstanceData0 : TEXCOORD1,
									 float3 vInstanceData1 : TEXCOORD2,
									 float3 vInstanceData2 : TEXCOORD3,
									 float3 vInstanceData3 : TEXCOORD4)
{
	VS_OUTPUT_EARLYZ Out;

	float4x4 matWorldOfInstance = build_instance_frame_matrix(vInstanceData0, vInstanceData1, vInstanceData2, vInstanceData3);
	float4 vWorldPos = mul(matWorldOfInstance, float4(vPosition.xyz, 1.0f));

	// No wind here, and that is not an omission: vs_flora_Instanced in mbsrc.fx does not
	// apply it either, so instanced foliage does not sway in the frame. Adding it here would
	// make the silhouette sway while the plant stood still - the very fault this file is
	// written to cure, only the other way round.
	Out.Pos = mul(matViewProj, vWorldPos);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

VS_OUTPUT_EARLYZ vs_earlyz_skinned(float4 vPosition : POSITION, float2 tc : TEXCOORD0,
								   float4 vBlendWeights : BLENDWEIGHT, float4 vBlendIndices : BLENDINDICES)
{
	VS_OUTPUT_EARLYZ Out;

	float4 vObjectPos = mul(matWorldArray[vBlendIndices.x], vPosition) * vBlendWeights.x
					  + mul(matWorldArray[vBlendIndices.y], vPosition) * vBlendWeights.y
					  + mul(matWorldArray[vBlendIndices.z], vPosition) * vBlendWeights.z
					  + mul(matWorldArray[vBlendIndices.w], vPosition) * vBlendWeights.w;

	Out.Pos = mul(matWorldViewProj, vObjectPos);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

// Thrown away the way the FRAME throws it, which is not by throwing anything: the frame
// multiplies the vertex colour's alpha by the fade and lets the material's alpha test decide,
// per pixel. The first version of this put the vertex at z = -1 instead, and that is a quieter
// fault than it looks - a card's four corners are at different distances, so at the boundary
// some go and some stay, Direct3D clips the triangle against the near plane and re-tessellates
// it, and the wedge that survives is written at z = -1 over the far clip: nearer than anything
// in the scene. In Napoleonic Wars it stood in the depth as a bright sliver across the view.
//
// So the fade travels to the pixel and is tested there, against the same product the frame
// tests - texture alpha times the fade - and the same reference the engine sends.
VS_OUTPUT_EARLYZ_FADE vs_earlyz_billboard(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ_FADE Out;

	float4 vWorldPos = (float4)mul(matWorld, vPosition);
	float3 view_vec = (vCameraPos.xyz - vWorldPos.xyz);
	float dist_to_vertex = length(view_vec);

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	Out.Fade = saturate(0.5f + ((dist_to_vertex - flora_detail_fade) / flora_detail_fade_inv));
	return Out;
}

// The card's own pixel test. The fade is the module's, the reference the engine's, and the
// product of the two with the texture is what the frame's alpha test sees.
float4 ps_earlyz_billboard(VS_OUTPUT_EARLYZ_FADE In) : COLOR
{
	clip(tex2D(earlyz_alphatest_sampler, In.Tex0).a * In.Fade - alpha_ref);
	return In.Depth;
}

float4 ps_earlyz_solid(VS_OUTPUT_EARLYZ In) : COLOR
{
	return In.Depth;
}

float4 ps_earlyz_alphatested(VS_OUTPUT_EARLYZ In) : COLOR
{
	// texkill, which is what the stock effect does: the whole pixel goes, depth included,
	// so a leaf writes no depth where its texture is transparent.
	clip(tex2D(earlyz_alphatest_sampler, In.Tex0).a - alpha_ref);
	return In.Depth;
}

// How far the generated hair is swayed. Ours, and the engine sends it here per mesh and behind
// the same flag the frame uses, so a helmet sitting on the hair material stands still in both.
// Zero is an engine that does not know the parameter, and then this twin is the plain one.
float fWse2HairSway = 0.0f;

// The hair, which the net was otherwise holding out of the depth: its technique reads the clock,
// and a record that reads the clock with no twin is kept out, where it reads as see-through in
// everything that samples the depth. A centimetre of sway is far less wrong than that.
//
// The expression is mbsrc.fx's own, checked against it at build time. Only the ENDS move - the
// ramp is what keeps a crown braid from sliding around the skull - and the texture coordinate is
// deliberately left alone there, so it is left alone here too.
VS_OUTPUT_EARLYZ vs_earlyz_hair(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	float hang = saturate((0.02f - vPosition.y) * 8.0f);

	float3 sway;
	sway.x = 0.0100f * sin(5.0f * vPosition.y + 2.0f * time_var) * hang;
	sway.y = 0.0f;
	sway.z = 0.0080f * sin(4.0f * vPosition.y + 1.7f * time_var) * hang;

	vPosition.xyz += sway * fWse2HairSway;

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

#define EARLYZ_TECHNIQUE(name, vs, ps) \
	technique name \
	{ \
		pass P0 \
		{ \
			VertexShader = compile vs_2_0 vs(); \
			PixelShader = compile ps_2_0 ps(); \
		} \
	}

EARLYZ_TECHNIQUE(earlyz_normal_solid_shader,                  vs_earlyz,           ps_earlyz_solid)
EARLYZ_TECHNIQUE(earlyz_normal_solid_shader_Instanced,        vs_earlyz_instanced, ps_earlyz_solid)
EARLYZ_TECHNIQUE(earlyz_normal_alphatested_shader,            vs_earlyz,           ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_normal_alphatested_shader_Instanced,  vs_earlyz_instanced, ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_skinned_solid_shader,                 vs_earlyz_skinned,   ps_earlyz_solid)
EARLYZ_TECHNIQUE(earlyz_skinned_alphatested_shader,           vs_earlyz_skinned,   ps_earlyz_alphatested)

// Named after the records rather than after the job, because that is how the engine finds a
// twin. Both billboard records get it: the fade above is what hides either of them.
EARLYZ_TECHNIQUE(earlyz_tree_billboards_dot3_alpha,           vs_earlyz_billboard, ps_earlyz_billboard)
EARLYZ_TECHNIQUE(earlyz_tree_billboards_flora,                vs_earlyz_billboard, ps_earlyz_billboard)

// The hair, whose vertex shader in mbsrc.fx now reads the clock - see fWse2HairSway there.
// Both base records get a twin: the module declares a blended and a noblend hair technique
// and a shader record may name either, while the engine's own fallback serves the shadow
// kinds of each from the one name.
EARLYZ_TECHNIQUE(earlyz_hair_shader_aniso,                    vs_earlyz_hair,      ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_hair_shader_aniso_noblend,            vs_earlyz_hair,      ps_earlyz_alphatested)

// The module's own cut on top of the engine's reference, one per component.
#define EARLYZ_MODULE_CUTOUT_PS(name, clip_component) \
	float4 name(VS_OUTPUT_EARLYZ In) : COLOR \
	{ \
		float4 tex_col = tex2D(earlyz_alphatest_sampler, In.Tex0); \
		clip(tex_col.a - alpha_ref); \
		clip(tex_col.a - clip_component); \
		return In.Depth; \
	}

EARLYZ_MODULE_CUTOUT_PS(ps_earlyz_module_flora, vWse2FoliageClip.x)
EARLYZ_MODULE_CUTOUT_PS(ps_earlyz_module_grass, vWse2FoliageClip.y)

// The twins. Each is named after the record it stands in for, which is how the engine finds
// it, and one twin serves every kind of that record: this module moves the lit and the
// preshaded variant of each plant by the same expression, so the depth has no need to tell
// them apart. Where a module's kinds do differ, the twin for a kind is named exactly as the
// technique it twins - earlyz_X_PRESHADED for X_PRESHADED.
//
// grass_no_shadow is a record of its own and so gets a twin of its own, pointing at the same
// shader: the module draws it with the same grass wind.
//
// tree_billboards_flora takes the stock shader, because the module's billboard vertex shader
// does not move the vertex at all. The distant cards belong in the depth texture and stand
// still in it, which is exactly what the frame does with them.
//
// Absent on purpose: flora_Instanced. The engine does not use a twin for an instanced draw -
// the instance stream is bound either way and these shaders do not declare it - so instanced
// foliage stays out of the depth texture, exactly as it was.
EARLYZ_TECHNIQUE(earlyz_flora,                    vs_earlyz_flora,                    ps_earlyz_module_flora)
EARLYZ_TECHNIQUE(earlyz_flora_topmove,            vs_earlyz_flora_topmove,            ps_earlyz_module_flora)
EARLYZ_TECHNIQUE(earlyz_flora_bottommove,         vs_earlyz_flora_bottommove,         ps_earlyz_module_flora)
EARLYZ_TECHNIQUE(earlyz_flora_leftmove,           vs_earlyz_flora_leftmove,           ps_earlyz_module_flora)
EARLYZ_TECHNIQUE(earlyz_flora_rightmove,          vs_earlyz_flora_rightmove,          ps_earlyz_module_flora)
EARLYZ_TECHNIQUE(earlyz_flora_topleftmove,        vs_earlyz_flora_topleftmove,        ps_earlyz_module_flora)
EARLYZ_TECHNIQUE(earlyz_flora_toprightmove,       vs_earlyz_flora_toprightmove,       ps_earlyz_module_flora)
EARLYZ_TECHNIQUE(earlyz_flora_topleftrightmove,   vs_earlyz_flora_topleftrightmove,   ps_earlyz_module_flora)
EARLYZ_TECHNIQUE(earlyz_flora_bottomleftmove,     vs_earlyz_flora_bottomleftmove,     ps_earlyz_module_flora)
EARLYZ_TECHNIQUE(earlyz_flora_bottomrightmove,    vs_earlyz_flora_bottomrightmove,    ps_earlyz_module_flora)
EARLYZ_TECHNIQUE(earlyz_flora_flowermove,         vs_earlyz_flora_flowermove,         ps_earlyz_module_flora)
EARLYZ_TECHNIQUE(earlyz_flora_sprucemove,         vs_earlyz_flora_sprucemove,         ps_earlyz_module_flora)
EARLYZ_TECHNIQUE(earlyz_flora_oimleavesmove,      vs_earlyz_flora_oimleavesmove,      ps_earlyz_module_flora)
EARLYZ_TECHNIQUE(earlyz_grass,                    vs_earlyz_grass,                    ps_earlyz_module_grass)
EARLYZ_TECHNIQUE(earlyz_grass_no_shadow,       vs_earlyz_grass,          ps_earlyz_module_grass)

// And the instanced record, which takes the stock instanced shader because the module
// does not sway instanced foliage either - its own call to the wind is commented out
// inside vs_flora_Instanced. Without a twin of this name the record has nothing to
// admit it to the pass at all, so every instanced plant goes missing from the depth
// texture rather than merely standing unswayed in it.
EARLYZ_TECHNIQUE(earlyz_flora_Instanced,       vs_earlyz_instanced,      ps_earlyz_module_flora)

// And the flags, two technique names apiece because the module declares a bumped and an
// unbumped record for each and the bump makes no difference to where the vertex goes. Named
// after the TECHNIQUE and not the record, which is what the engine looks up - so the record
// called pennon_shader_vertical is served by earlyz_pennon_vertical_shader, after the
// technique it names.
//
// Alpha tested rather than solid, and that is the one choice here worth explaining:
// pennon_shader carries eight materials, seven of them opaque and one cut at 136. A twin is
// one technique for the whole record, so before the pre-pass learned to send a reference
// that cuts nothing where there is no test, neither choice was right for both of them -
// solid would have written the Confederate colour as a full rectangle, and alpha tested
// would have cut the other seven against whatever texture the stage was left holding.
EARLYZ_TECHNIQUE(earlyz_pennon_shader,          vs_earlyz_pennon,         ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_pennon_shader_nobump,   vs_earlyz_pennon,         ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_flag_shader,            vs_earlyz_flag,           ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_flag_shader_nobump,     vs_earlyz_flag,           ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_sail_shader,            vs_earlyz_sail,           ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_sail_shader_nobump,     vs_earlyz_sail,           ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_ctf_pennon_shader,      vs_earlyz_ctf_pennon,     ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_ctf_pennon_shader_nobump, vs_earlyz_ctf_pennon,   ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_pennon_vertical_shader, vs_earlyz_pennon_vertical, ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_pennon_vertical_shader_nobump, vs_earlyz_pennon_vertical, ps_earlyz_alphatested)
