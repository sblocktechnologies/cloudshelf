package com.sblock.cloudshelf.ui.theme

import androidx.compose.foundation.Image
import androidx.compose.foundation.border
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import com.sblock.cloudshelf.R

/** The supplied rendered app mark, clipped only to its own rounded-square silhouette. */
@Composable
fun CloudShelfLogo(modifier: Modifier = Modifier) {
    val shape = RoundedCornerShape(22)
    Image(
        painter = painterResource(R.drawable.cloudshelf_logo),
        contentDescription = null,
        contentScale = ContentScale.Fit,
        modifier = modifier.clip(shape).border(.5.dp, Color.White.copy(alpha = .34f), shape),
    )
}
