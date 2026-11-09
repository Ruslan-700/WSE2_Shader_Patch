// The depth pre-pass for Viking Conquest.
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
// WHAT MAKES THIS MODULE DIFFERENT FROM NAPOLEONIC WARS. Here the kinds of one record do not
// agree with each other. flora moves by a world height it recomputes in the lit technique and
// by the alpha of the vertex colour in the preshaded one; grass and flora_map move in the lit
// technique and stand still in the preshaded one. Which of them the frame draws is a setting -
// iFloraShadows picks the preshaded flora techniques or the lit ones - so a single twin per
// record would have been right for whichever the player happened to have set. Each kind
// therefore gets a twin of its own, named exactly as the technique it twins.
//
// WHAT THE ENGINE DOES WITH IT. A record whose technique is called X is given a depth
// technique called earlyz_X, and earlyz_X_PRESHADED for its preshaded kind; the pre-pass draws
// with those instead of its own table. Only the records named at the bottom have one;
// everything else in this module keeps the depth it always had, because the engine would
// rather leave a plant out of the depth texture than write a pose it cannot match. The names
// it found are printed in the log as EARLYZ twins=, since a misspelt twin is otherwise silent.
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
// vWindStrength is the module's, set from its scripts with set_shader_param_float. The engine
// sends a script parameter to this effect as well as to the main one wherever both declare the
// name, and that is what lets the two passes bend a plant by the same number at the same
// moment. The default is the module's own, so a frame drawn before the script has spoken
// matches too.
//
// The three constants below are the module's own literals, not settings - copied so the
// expressions read here as they read there.
float time_var;
float vWindStrength = 0.01f;
// And the second of the module's two wind parameters, which is NOT a vector: it is a
// bearing in degrees, read in one place only, and what it turns is the canvas of a sail.
// It is here for that one reader, with the module's own default for the same reason the
// strength has it - a frame drawn before the script has spoken has to match too.
float vWindDirection = 0.01f;
// And the season, which the module's scripts set and which its texture scroll reads through
// GetSeasonWindFactor: in winter the leaves shimmer at a quarter strength. The depth has to
// know, because that scroll is half of what a cut-out leaf's silhouette IS.
float vSeason = 1.0f;

const float2 TreeAmplitude = float2(0.9,1);
const float2 TreePeriod = float2(0.025,100);
const float tree_rate = float(1.5);

// The other slots the module cuts its leaves out of. Named so that the engine finds them,
// and sent only to an effect that asks for them.
texture earlyz_alphatest_texture_diffuse_2;
sampler earlyz_alphatest_sampler_diffuse_2 = sampler_state
{
	Texture = <earlyz_alphatest_texture_diffuse_2>;
};

texture earlyz_alphatest_texture_bump;
sampler earlyz_alphatest_sampler_bump = sampler_state
{
	Texture = <earlyz_alphatest_texture_bump>;
};

texture earlyz_alphatest_texture_environment;
sampler earlyz_alphatest_sampler_environment = sampler_state
{
	Texture = <earlyz_alphatest_texture_environment>;
};

texture earlyz_alphatest_texture_specular;
sampler earlyz_alphatest_sampler_specular = sampler_state
{
	Texture = <earlyz_alphatest_texture_specular>;
};

// The module's own cut, with the module's own default. The engine does not write this name -
// it only looks for readers of it - so the value here is the one the module's source carries,
// and it matters: the frame applies BOTH this clip and the material's alpha test, and for
// grass this one is the stricter of the two. The material cuts grass at 8/255 = 0.031 and the
// module at 0.1, so a twin obeying only the reference kept a fringe the frame had thrown away.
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
float GetWindAmount(float e)
{	
	float wind = vWindStrength * e; 
	wind = max(1.5,wind);

	return wind; 
}

float GetWindAmountNew(float e, float position_z)
{	
	float wind = vWindStrength * e; 
	wind = max(1.5,wind);

	float z_factor = clamp(position_z * 0.03 - 0.01, 0.0, 0.5);
	
	return wind * z_factor; //!
}

float GetWindDirection(float e)
{	
	return vWindDirection * e; 
}

float GetSeason()
{	
	//float Season = 3;//vSeason +1;
	return vSeason; 
}

float GetSeasonWindFactor()	//!
{	
	if ((vSeason > 2.5)) //3= winter
	{
		return 0.25f;
	}
	return 1.0f;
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

// flora, the lit kind. The displacement is read from a world height the module recomputes
// from a position whose w it has replaced - a trick of its own, copied as it stands.
VS_OUTPUT_EARLYZ vs_earlyz_flora(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	float4 vPositionAltered = float4(vPosition.xyz,vPosition.z-0.1);
	float4 ShadowedPos = (float4)mul(matWorld,vPositionAltered);

	float windAmount = sin(time_var*0.1014) + cos(time_var*0.1413);
	windAmount*=windAmount;
	float2 treePos = vPosition.xy;
	float t2 = time_var + dot( treePos , float2(6.5,4.5)) ;
	float windPhase = sin(t2*3.9)*cos(t2*2.3);
	vPosition.xy += float2(0.018,0.018)
				    *windPhase*(windAmount+0.2)
				   *(ShadowedPos.z*0.1);
	vPosition.z += 0.02 * sin(0.1* vPosition.y + 0.7 * time_var);

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

// flora, the preshaded kind, and NOT the same expression: the height comes from the alpha of
// the vertex colour, where the module's own comment says a tool stored the distance from the
// ground. So this one needs COLOR0, and the lit one above does not.
VS_OUTPUT_EARLYZ vs_earlyz_flora_preshaded(float4 vPosition : POSITION, float4 vColor : COLOR0, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	float windAmount = sin(time_var*0.1014) + cos(time_var*0.1413);
	windAmount*=windAmount;
	float2 treePos = vPosition.xy;
	float t2 = time_var + dot( treePos , float2(6.5,4.5)) ;
	float windPhase = sin(t2*3.9)*cos(t2*2.3);
	vPosition.xy += float2(0.018,0.018)
				    *windPhase*(windAmount+0.2)
				   *vColor.w;

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

// flora_season, both kinds, which do agree here. Note the module takes its phase from the
// world position's z and y and calls the pair x and y - copied as it stands, because this
// file has to match the frame rather than correct it.
VS_OUTPUT_EARLYZ vs_earlyz_flora_season(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	float4 WorldPosit = (float4)mul(matWorld,vPosition);
	float WindFactor = 0.333 * GetWindAmountNew(1.0f, vPosition.z); //range of 0 to 3

	float2 WorldPosition = float2(WorldPosit.z,WorldPosit.y);
	float timer_variable = tree_rate * time_var;
	float2 OriginalPosition = float2(vPosition.x,vPosition.y);
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.5)) * sin(TreePeriod.x *  WorldPosition.x + (timer_variable));
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.5)) * sin((TreePeriod.x * 0.5) * WorldPosition.x + ((0.2*timer_variable)));
	vPosition.y = vPosition.y + (WindFactor*(TreeAmplitude.x*0.5)) * sin((TreePeriod.x * 0.76) * WorldPosition.x + ((1.1*timer_variable)));

	vPosition.z -= 0.3*sqrt(pow((OriginalPosition.x-vPosition.x),2));

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	float2 coords = float2(tc.x,tc.y);
	coords.x = tc.x + ((WindFactor*1.5*(0.033* (1-tc.y))) * sin(5 * (1-tc.y) + 1.75*timer_variable)); //
	coords.x = coords.x + ((WindFactor*1.5*(0.10* (1-tc.y))) * sin(5 * (1-tc.y) + 0.25*timer_variable)); //
	float moveamount = sin(time_var + dot(vPosition.xy , float2(6.5,4.5))) * GetSeasonWindFactor();	//! GetSeasonWindFactor
    coords.x +=  0.015*moveamount;
	
	coords.x = lerp(coords.x, tc.x, saturate(tc.y*tc.y+0.1f));	//!

	Out.Tex0 = coords;
	return Out;
}

// flora_season_grass, both kinds. The same shape as above with smaller amplitudes, a much
// higher period on two of the three terms, and the module's own mask on the texture
// coordinate; the module leaves its own height correction commented out here, so this does
// too.
VS_OUTPUT_EARLYZ vs_earlyz_flora_season_grass(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	float4 WorldPosit = (float4)mul(matWorld,vPosition);
	float timer_variable = tree_rate * time_var;
	float WindFactor = 0.333 * GetWindAmountNew(1.0f, vPosition.z); //range of 0 to 3

	if ((tc.y < 0.15)||((tc.y > 0.165) && (tc.y < 0.320))||((tc.x > 0.500) && (tc.y > 0.330) && (tc.y < 0.640)))
	{
	float2 WorldPosition = float2(WorldPosit.z,WorldPosit.y);
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.35)) * sin(TreePeriod.x *  WorldPosition.x + (timer_variable));
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.35)) * sin((TreePeriod.x * 30.5) * WorldPosition.x + ((0.2*timer_variable)));
	vPosition.y = vPosition.y + (WindFactor*(TreeAmplitude.x*0.35)) * sin((TreePeriod.x * 30.76) * WorldPosition.x + ((1.1*timer_variable)));
	}

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	float2 coords = float2(tc.x,tc.y);
	float moveamount = sin(time_var + dot(vPosition.xy , float2(6.5,4.5))) * GetSeasonWindFactor();	//: GetSeasonWindFactor
    coords.x +=  0.015*moveamount;
	
	coords.x = lerp(coords.x, tc.x, saturate(tc.y*tc.y+0.1f));	//!

	Out.Tex0 = coords;
	return Out;
}

// grass, the lit kind. The same as flora_season_grass except that the module does apply the
// height correction here, at a tenth rather than three tenths. The preshaded kind of this
// record does not move at all, which is why it is given the stock shader below instead of
// falling back to this one.
VS_OUTPUT_EARLYZ vs_earlyz_grass(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	float4 WorldPosit = (float4)mul(matWorld,vPosition);
	float timer_variable = tree_rate * time_var;
	float WindFactor = 0.333 * GetWindAmountNew(1.0f, vPosition.z); //range of 0 to 3

	if ((tc.y < 0.15)||((tc.y > 0.165) && (tc.y < 0.320))||((tc.x > 0.500) && (tc.y > 0.330) && (tc.y < 0.640)))
	{
	float2 WorldPosition = float2(WorldPosit.z,WorldPosit.y);
	float2 OriginalPosition = float2(vPosition.x,vPosition.y);
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.35)) * sin(TreePeriod.x *  WorldPosition.x + (timer_variable));
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.35)) * sin((TreePeriod.x * 30.5) * WorldPosition.x + ((0.2*timer_variable)));
	vPosition.y = vPosition.y + (WindFactor*(TreeAmplitude.x*0.35)) * sin((TreePeriod.x * 30.76) * WorldPosition.x + ((1.1*timer_variable)));
	vPosition.z -= 0.1*sqrt(pow((OriginalPosition.x-vPosition.x),2));
	}

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	float2 coords = float2(tc.x,tc.y);
	float moveamount = sin(time_var + dot(vPosition.xy , float2(6.5,4.5))) * GetSeasonWindFactor();	//! GetSeasonWindFactor
    coords.x +=  0.015*moveamount;
	
	coords.x = lerp(coords.x, tc.x, saturate(tc.y*tc.y+0.1f));	//!

	Out.Tex0 = coords;
	return Out;
}

// flora_map, the lit kind, which is the world map's foliage. Two sines on the object
// position, and again the preshaded kind does not move.
VS_OUTPUT_EARLYZ vs_earlyz_flora_map(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	vPosition.z += 0.01 * sin(0.7* vPosition.y + 0.5 * time_var);
	vPosition.x += 0.015 * sin(0.9* vPosition.y + 0.4 * time_var);

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

// dot3_bark, the TRUNK - and this is the record that cost the longest search in the series,
// because every assumption behind the twin mechanism pointed away from it. It is not foliage:
// it is opaque, alpha tested nowhere, and it was in the depth texture from the day the pass
// existed. bFoliageInDepthPass does not gate it, the flora wind does not reach it, and the
// diagnostics named only alpha tested records, so it was invisible from every direction while
// the search went through the leaves, the cards and the clock.
//
// What it does is bend the trunk by its own expression, weighted (1-tc.y) so that the foot of
// the tree does not move and the crown moves by up to nine tenths of a metre. Written in the
// depth at rest, that is a still trunk standing beside the drawn one, and the occlusion then
// shades the sky along it - which reads as a pale second trunk, not as a lagging silhouette.
//
// Copied out of vs_main_bump_bark unchanged, down to the squared saturate and the sqrt of a
// square that is there to take an absolute value.
VS_OUTPUT_EARLYZ vs_earlyz_bark(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	float4 WorldPosit = (float4)mul(matWorld,vPosition);
	float WindFactor = 0.333 * GetWindAmountNew(1.0f, vPosition.z); //range of 0 to 3

	if(tc.y < 0.90)
	{
	float timer_variable = tree_rate * time_var;
	float2 WorldPosition = float2(WorldPosit.z,WorldPosit.y);
	float2 OriginalPosition = float2(vPosition.x,vPosition.y);

	float treeamp = (saturate(pow((1-tc.y)+0.2,2))) * TreeAmplitude.x;
	treeamp *= WindFactor;
	vPosition.x = vPosition.x + treeamp * sin(TreePeriod.x *  WorldPosition.x + (timer_variable));

	vPosition.x = vPosition.x + treeamp * sin((TreePeriod.x * 0.5)  * WorldPosition.x + (0.2*timer_variable));
	vPosition.y = vPosition.y + treeamp * sin((TreePeriod.x * 0.76)  * WorldPosition.x + (1.1*timer_variable));

	vPosition.z -= 0.3*sqrt(pow((OriginalPosition.x-vPosition.x),2));
	}

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

// flora_season, the preshaded kind. The vertex half is the same three sines as above, copied
// again rather than shared, because sharing it would hide that the two kinds agree here by
// accident of the module's writing and not by construction. The texture half is NOT the same.
VS_OUTPUT_EARLYZ vs_earlyz_flora_season_preshaded(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	float4 WorldPosit = (float4)mul(matWorld,vPosition);
	float WindFactor = 0.333 * GetWindAmountNew(1.0f, vPosition.z); //range of 0 to 3

	float2 WorldPosition = float2(WorldPosit.z,WorldPosit.y);
	float timer_variable = tree_rate * time_var;
	float2 OriginalPosition = float2(vPosition.x,vPosition.y);
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.5)) * sin(TreePeriod.x *  WorldPosition.x + (timer_variable));
	vPosition.x = vPosition.x + (WindFactor*(TreeAmplitude.x*0.5)) * sin((TreePeriod.x * 0.5) * WorldPosition.x + ((0.2*timer_variable)));
	vPosition.y = vPosition.y + (WindFactor*(TreeAmplitude.x*0.5)) * sin((TreePeriod.x * 0.76) * WorldPosition.x + ((1.1*timer_variable)));

	vPosition.z -= 0.3*sqrt(pow((OriginalPosition.x-vPosition.x),2));

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;

	float2 coords = float2(tc.x,tc.y);
	coords.x = tc.x + ((0.033* (1-tc.y)) * sin(5 * (1-tc.y) + 1.75*timer_variable)); //
	coords.x = coords.x + ((0.10* (1-tc.y)) * sin(5 * (1-tc.y) + 0.25*timer_variable)); //
	Out.Tex0 = coords;
	return Out;
}

// standart_noskin_bump_specmap_high_sails, the SAIL - and after the trunk this is the
// largest surface in any of the three modules that the frame moves and the depth did not.
// Twelve materials, every ship's canvas in the module, and the displacement is the biggest
// of the lot: WindFactor is max(1.5, vWindStrength), so it never falls below one and a half,
// and the three terms it drives come to about three quarters of a metre at worst. Written at
// rest that is a flat sail in the depth beside a bellied one in the frame - and a sail fills
// far more of the screen than a trunk does.
//
// It needs the whole tangent basis, which is the one thing that made this twin look harder
// than it is: the module decides HOW MUCH to belly from the angle between the face normal and
// the wind, and it works that angle out in tangent space. The basis arrives for nothing - the
// record carries shf_uses_normal_map, and renderMeshEarlyZ binds the same vertex declaration
// the frame binds, so NORMAL, TANGENT and BINORMAL are all in the stream already. matWorld
// arrives for nothing too: the pre-pass sends it to every twin whether it asked or not.
//
// The body below is SLICED out of vs_main_standart_sails rather than retyped, down to the
// dead first line and the misspelt comment. The pinning mask comes with it, and that is the
// part worth naming: nine corners of the UV map stay put in the frame, and a twin that moved
// them would disagree exactly where the canvas meets the spar, which is where the eye is.
VS_OUTPUT_EARLYZ vs_earlyz_sails(float4 vPosition : POSITION, float3 vNormal : NORMAL, float2 tc : TEXCOORD0, float3 vTangent : TANGENT, float3 vBinormal : BINORMAL)
{
	VS_OUTPUT_EARLYZ Out;

	float4 vPos_without_movement = vPosition;
	//LAGRANDMASTER SAIL MVOEMENT
	float WindFactor = GetWindAmount(1.0f);
	float WindRotation = GetWindDirection(1.0f);
	float2 UV;
	UV.x = tc.x;
	UV.y = 1-tc.y;
	
    // below line defines 9 sections/ points where the vertices should not move
	// left bottom (actually top) 		|| left middle 										|| left top 							|| middle bottom  									|| middle middle 													|| middle top 											|| and so on
	if(((UV.y < 0.05) && (UV.x < 0.05)) || ((UV.x > 0.95) && (UV.y < 0.05)) || (UV.y > 0.95))
	{
		vPosition.x = 	vPosition.x;
	}
	else //if not in the fixed sections of uv map then we can wave
	{
	float3 vecObjectPos = vNormal;
	float4 vecWorldPositiom = (float4)mul(matWorld,vPosition);
	float4 vecObjPositiom = (float4)mul(matWorld,vPosition);
	float3 vecWorldN = normalize(mul((float3x3)matWorld, vNormal)); //normal in world space
	float3 vecWorld_binormal = normalize(mul((float3x3)matWorld, vBinormal)); //normal in world space
	float3 vecWorld_tangent  = normalize(mul((float3x3)matWorld, vTangent)); //normal in world space
	float3x3 TBNMatrix = float3x3(vecWorld_tangent, vecWorld_binormal, vecWorldN); 
	
	
	//define north
	float3 NorthDir;
	NorthDir.x = 0.001;
	NorthDir.y = 0.99;
	NorthDir.z = 0.001;
	
	//initially set wind direction to north
	float4 WindDir = 1;
	WindDir.xyz = NorthDir;
	
	//get degrees to rotate wind direction
	float radians = WindRotation * 0.0174532925; //convert degrees to radians
	
	
	//ROTATE Wind direction from north to actual direction of wind // ROTATE VECTOR ON Z AXIS EQUATION
	WindDir.x = (cos(radians)*NorthDir.x) - (sin(radians)*NorthDir.y);
	WindDir.y = (sin(radians)*NorthDir.x) + (cos(radians)*NorthDir.y);
	
	float4 WindDirection = 1;
	WindDirection.xyz= mul(TBNMatrix, WindDir);
	

	float ObjdotWind = (dot(vecObjectPos.xy, WindDirection.xy)); // gets angle between object and wind direction
	//  1 and minus 1 - face normal is perpendicular to wind dir, 0 - face normal is parallel to wind dir
	
	float inflate = ObjdotWind;
	if (inflate < 0) //takes negatives and makes them positive so scale is from 0 (normal is parallel to wind dir) to 1 (normal is perpendicular to wind dir)
	{
	inflate = 0- inflate;
	}

	inflate *= WindFactor;
	 
	vPosition.x += ((inflate/6)) * sin(1.5* vPosition.y + (1.6 * WindFactor) * time_var);//inflate is 0 (normal is parallel to wind dir) to 1 (normal is perpendicular to wind dir)
    vPosition.x += ((inflate/4)) * sin(0.6* vPosition.y +  WindFactor * time_var); //creates wave moving along sails on y axis (side to side)
	
	inflate = 1 - inflate; //inverse so that inflate is 0 (normal is perpendicular to wind dir) to 1 (normal is parallel to wind dir)
	vPosition.x += ((inflate/4)) * sin(0.6* vPosition.z + WindFactor * time_var); //creates wave moving down sails on z axis
}


	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc;
	return Out;
}

// The map foliage carries a height as well as a coordinate, because its cut depends on one.
struct VS_OUTPUT_EARLYZ_MAP
{
	float4 Pos   : POSITION;
	float3 Tex0  : TEXCOORD0;
	float  Depth : TEXCOORD1;
};

// flora_map, the lit kind, rewritten against the wider struct. The displacement is the same
// two sines as the plain twin above; what is new is Tex0.z, which is the module's own
// 0.7 * (world z - 1.5) and the only thing the snow blend is driven by.
VS_OUTPUT_EARLYZ_MAP vs_earlyz_flora_map_height(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ_MAP Out;

	vPosition.z += 0.01 * sin(0.7* vPosition.y + 0.5 * time_var);
	vPosition.x += 0.015 * sin(0.9* vPosition.y + 0.4 * time_var);

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;

	float4 vWorldPos = (float4)mul(matWorld, vPosition);

	Out.Tex0.xy = tc;
	Out.Tex0.z = (0.7f * (vWorldPos.z - 1.5f));
	return Out;
}

// And the preshaded kind, which does not move the vertex at all - the module's own
// vs_flora_map_no_shadow leaves it alone - but still needs the coordinate and a height slot
// to keep one pixel shader serving both.
VS_OUTPUT_EARLYZ_MAP vs_earlyz_flora_map_height_still(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ_MAP Out;

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;

	float4 vWorldPos = (float4)mul(matWorld, vPosition);

	Out.Tex0.xy = tc;
	Out.Tex0.z = (0.7f * (vWorldPos.z - 1.5f));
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

// Viking Conquest's hair, which the net was holding out of the depth and which therefore read as
// see-through in everything that samples it. Both of its hair shaders read the clock, so both
// need a twin; only one of them sways the strands.
//
// The coordinate matters as much as the position here. These materials carry alpha test 128, so
// the silhouette is cut from the texture - and both shaders scroll that coordinate by a hundredth
// with time. A twin that swayed the vertex and handed over an unscrolled coordinate would cut the
// strands in one place while the frame cut them in another, which is the fault the season foliage
// taught, with the pieces in the same order.
//
// The constants and the branches are the module's own, copied rather than retyped and checked
// against its source at build time.
VS_OUTPUT_EARLYZ vs_earlyz_hair_aniso(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	float2 Period = float2(25,20);
	float2 Amplitude = float2(0.01,0.008);

	if (vPosition.y < 0.08)
	{
		vPosition.x = vPosition.x + Amplitude.x * sin(Period.x * vPosition.y + 2*time_var);
		vPosition.z = vPosition.z + Amplitude.y * sin(Period.y * vPosition.y + 2*time_var);
	}
	else if (vPosition.z > 0.085)
	{
		vPosition.x = vPosition.x + (Amplitude.y*0.35) * sin(Period.x * vPosition.y + 1.7*time_var);
		vPosition.y = vPosition.y + (Amplitude.y*0.2) * sin(Period.y * vPosition.z + 1*time_var);
	}

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc + 0.01*float2(sin(Period.x * tc.y + 1.5*time_var), 0);
	return Out;
}

// The still one. It does not move a vertex, but it scrolls the same coordinate, so without a twin
// it was held out for exactly the same reason and the cut-out has to follow in exactly the same
// way.
VS_OUTPUT_EARLYZ vs_earlyz_hair_aniso_static(float4 vPosition : POSITION, float2 tc : TEXCOORD0)
{
	VS_OUTPUT_EARLYZ Out;

	float2 Period = float2(25,20);

	Out.Pos = mul(matWorldViewProj, vPosition);
	Out.Depth = Out.Pos.z / far_clip;
	Out.Tex0 = tc + 0.01*float2(sin(Period.x * tc.y + 1.5*time_var), 0);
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

// The module's own branch, copied in shape and in its odd comparisons (a season of exactly
// 0.5 falls through all four and keeps the diffuse, which is theirs to decide, not ours).
#define EARLYZ_SEASON_PS(name, summer_sampler, clip_component) \
	float4 name(VS_OUTPUT_EARLYZ In) : COLOR \
	{ \
		float4 tex_col = tex2D(earlyz_alphatest_sampler, In.Tex0); \
		float season = GetSeason(); \
		if (season < 0.5) \
		{ \
			tex_col = tex2D(earlyz_alphatest_sampler, In.Tex0); \
		} \
		else if ((season > 0.5)&&(season < 1.5)) \
		{ \
			tex_col = tex2D(summer_sampler, In.Tex0); \
		} \
		else if ((season > 1.5)&&(season < 2.5)) \
		{ \
			tex_col = tex2D(earlyz_alphatest_sampler_bump, In.Tex0); \
		} \
		else if ((season > 2.5)) \
		{ \
			tex_col = tex2D(earlyz_alphatest_sampler_specular, In.Tex0); \
		} \
		clip(tex_col.a - alpha_ref); \
		clip(tex_col.a - clip_component); \
		return In.Depth; \
	}

// flora, grass and the season trees take summer from the second diffuse; flora_season_grass
// takes it from the environment slot instead. The clip component is the module's: .x for the
// flora family, .y for grass - and grass is the one where it bites, because its material cuts
// at 8/255 where the module cuts at 0.1.
EARLYZ_SEASON_PS(ps_earlyz_season_flora, earlyz_alphatest_sampler_diffuse_2, vWse2FoliageClip.x)
EARLYZ_SEASON_PS(ps_earlyz_season_grass, earlyz_alphatest_sampler_diffuse_2, vWse2FoliageClip.y)
EARLYZ_SEASON_PS(ps_earlyz_season_grass_env, earlyz_alphatest_sampler_environment, vWse2FoliageClip.x)

// The lit kind: wave, then snow by height, then cut.
float4 ps_earlyz_flora_map(VS_OUTPUT_EARLYZ_MAP In) : COLOR
{
	float2 TexCoord = In.Tex0.xy;
	float4 wave_amp = tex2D(earlyz_alphatest_sampler_specular, In.Tex0.xy);
	wave_amp.r = saturate(wave_amp.r*0.01); //0.0 to 0.

	TexCoord.x += wave_amp.r * sin(10.9* TexCoord.y + 0.7 * time_var);

	float4 tex_col = tex2D(earlyz_alphatest_sampler, TexCoord);
	float4 tex_col_snow = tex2D(earlyz_alphatest_sampler_diffuse_2, TexCoord);
	float snow_amount = 1;

	float season = GetSeason();
	float height = In.Tex0.z;

	if (season > 2.5) //3= winter
	{
	height *= 2;
	height -= 0.7;
	}
	else
	{
	height *=0.1;
	}

	snow_amount = saturate(height * (snow_amount) - 1.5f);
	tex_col = lerp(tex_col,tex_col_snow,snow_amount);

	clip(tex_col.a - alpha_ref);
	clip(tex_col.a - vWse2FoliageClip.x);
	return In.Depth;
}

// The preshaded kind: a different wave and a hard threshold, both the module's own.
float4 ps_earlyz_flora_map_still(VS_OUTPUT_EARLYZ_MAP In) : COLOR
{
	float2 TexCoord = In.Tex0.xy;
	float4 wave_amp = tex2D(earlyz_alphatest_sampler_specular, In.Tex0.xy);
	wave_amp.r *= 0.5; //0.0 to 0.5
	wave_amp.r *= 0.1; //0.0 to 0.05

	TexCoord.x += wave_amp.r * sin(5.9* TexCoord.y + 0.7 * time_var);

	float4 tex_col = tex2D(earlyz_alphatest_sampler, TexCoord);

	clip(tex_col.a - alpha_ref);
	clip(tex_col.a - 0.05f);
	return In.Depth;
}

// The twins, named after the techniques they twin. Where a record's kinds displace alike one
// twin serves them all through the engine's fallback; where they do not, each kind is named.
//
// flora is the first case of the second kind: the lit technique reads a world height and the
// preshaded one reads the alpha of the vertex colour, so they get a twin each.
//
// grass and flora_map are the other case: the lit technique moves and the preshaded one does
// not, so the preshaded twin is the stock shader. Without it the fallback would have given
// them the moving twin and swayed a silhouette whose plant stands still - the same fault the
// other way round.
//
// tree_billboards_flora takes the stock shader for the same reason the Napoleonic Wars file
// gives it one: the module's billboard vertex shader does not move the vertex at all, so the
// distant cards belong in the depth texture and stand still in it.
//
// Absent on purpose: flora_Instanced. The engine does not use a twin for an instanced draw -
// the instance stream is bound either way and these shaders do not declare it - so instanced
// foliage stays out of the depth texture, exactly as it was.
EARLYZ_TECHNIQUE(earlyz_flora,                          vs_earlyz_flora,              ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_flora_PRESHADED,                vs_earlyz_flora_preshaded,    ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_flora_season,                   vs_earlyz_flora_season,       ps_earlyz_season_flora)
EARLYZ_TECHNIQUE(earlyz_flora_season_PRESHADED,         vs_earlyz_flora_season_preshaded, ps_earlyz_season_flora)
EARLYZ_TECHNIQUE(earlyz_flora_season_grass,             vs_earlyz_flora_season_grass, ps_earlyz_season_grass_env)
EARLYZ_TECHNIQUE(earlyz_grass,                          vs_earlyz_grass,              ps_earlyz_season_grass)
EARLYZ_TECHNIQUE(earlyz_grass_PRESHADED,                vs_earlyz,                    ps_earlyz_season_grass)
EARLYZ_TECHNIQUE(earlyz_grass_no_shadow,                vs_earlyz,                    ps_earlyz_season_grass)
EARLYZ_TECHNIQUE(earlyz_flora_map,                      vs_earlyz_flora_map_height,   ps_earlyz_flora_map)
EARLYZ_TECHNIQUE(earlyz_flora_map_PRESHADED,            vs_earlyz_flora_map_height_still, ps_earlyz_flora_map_still)

// And the trunk, which is not foliage at all. Solid rather than alpha tested, because the
// engine only binds the cut-out texture and its reference for a material that carries an
// alpha test, and bark carries none - an alpha tested twin here would clip against whatever
// the stage was left holding.
EARLYZ_TECHNIQUE(earlyz_dot3_bark,                      vs_earlyz_bark,               ps_earlyz_solid)

// And the sail, solid for the same reason the trunk is: its twelve materials carry no alpha
// test at all, so there is no cut-out to apply and an alpha tested twin would pay for a
// texture fetch it then ignores. Since the pre-pass began sending a reference that cuts
// nothing wherever there is no test, either choice would have been correct here - this is
// only the cheaper one.
EARLYZ_TECHNIQUE(earlyz_standart_noskin_bump_specmap_high_sails, vs_earlyz_sails,         ps_earlyz_solid)

// Alpha tested, unlike the bark and the sail above: these three materials really do carry a test,
// at 128, and hair without it is a solid card.
EARLYZ_TECHNIQUE(earlyz_hair_shader_aniso,              vs_earlyz_hair_aniso,         ps_earlyz_alphatested)
EARLYZ_TECHNIQUE(earlyz_hair_shader_aniso_static,       vs_earlyz_hair_aniso_static,  ps_earlyz_alphatested)

// And the instanced record, which takes the stock instanced shader because the module does
// not sway instanced foliage either - its own call to the wind is commented out inside
// vs_flora_Instanced. Without a twin of this name the record has nothing to admit it to the
// pass at all, so every instanced plant goes missing from the depth texture rather than
// merely standing unswayed in it.
EARLYZ_TECHNIQUE(earlyz_flora_Instanced,                vs_earlyz_instanced,          ps_earlyz_alphatested)
