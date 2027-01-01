import Anthropic from "@anthropic-ai/sdk";
import { betaZodOutputFormat } from "@anthropic-ai/sdk/helpers/beta/zod";
import OpenAI from "openai";
import { zodTextFormat } from "openai/helpers/zod";
import { DocumentSchema, instructions, type ExtractedDocument, type Locale, type ScanImage } from "./schema.js";

export interface Provider {
  name: string;
  extract(image: ScanImage, locale: Locale, signal?: AbortSignal): Promise<ExtractedDocument>;
}

const request = "Extract the data from this document.";
const standaloneTimeoutMs = 52_000;

export function anthropicProvider(): Provider {
  const client = new Anthropic({ maxRetries: 0, timeout: standaloneTimeoutMs });
  return {
    name: "anthropic",
    async extract(image, locale, signal) {
      const response = await client.beta.messages.parse(
        {
          model: process.env.ANTHROPIC_MODEL ?? "claude-opus-5-6",
          max_tokens: 16000,
          betas: ["server-side-fallback-2026-07-01"],
          fallbacks: "default",
          system: instructions(locale),
          output_config: { effort: "medium", format: betaZodOutputFormat(DocumentSchema) },
          messages: [
            {
              role: "user",
              content: [
                { type: "image", source: { type: "base64", media_type: image.mediaType, data: image.data } },
                { type: "text", text: request },
              ],
            },
          ],
        },
        signal ? { signal } : undefined,
      );
      if (response.stop_reason !== "end_turn" || !response.parsed_output) {
        throw new Error(`no usable output: ${response.stop_reason}`);
      }
      return response.parsed_output;
    },
  };
}

export function openAIProvider(): Provider {
  const client = new OpenAI({ maxRetries: 0, timeout: standaloneTimeoutMs });
  return {
    name: "openai",
    async extract(image, locale, signal) {
      const response = await client.responses.parse(
        {
          model: process.env.OPENAI_MODEL ?? "gpt-6.1-terra",
          max_output_tokens: 16000,
          store: false,
          reasoning: { effort: "low" },
          instructions: instructions(locale),
          text: { format: zodTextFormat(DocumentSchema, "document") },
          input: [
            {
              role: "user",
              content: [
                { type: "input_image", image_url: `data:${image.mediaType};base64,${image.data}`, detail: "high" },
                { type: "input_text", text: request },
              ],
            },
          ],
        },
        signal ? { signal } : undefined,
      );
      if (response.status !== "completed" || !response.output_parsed) {
        throw new Error(`no usable output: ${response.status}`);
      }
      return response.output_parsed;
    },
  };
}
