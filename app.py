import streamlit as st
from openai import OpenAI

st.title("🤖 AI Topic Explainer")

st.write("Learn difficult topics in simple language!")

topic = st.text_input("Enter a topic you want to learn:")

level = st.selectbox(
    "Choose explanation level:",
    ["Beginner", "Intermediate", "Advanced"]
)

if st.button("Explain Topic"):
    if not topic.strip():
        st.warning("Please enter a topic first.")
    else:
        try:
            client = OpenAI(
                api_key=st.secrets["OPENAI_API_KEY"]
            )

            prompt = f"""
            Explain the topic: {topic}

            Explanation level: {level}

            Include:
            1. Simple definition
            2. Detailed explanation
            3. Real-life examples
            4. Important points
            5. Short summary

            Use clear, student-friendly language.
            """

            with st.spinner("Generating explanation..."):
                response = client.responses.create(
                    model="gpt-4.1-mini",
                    input=prompt
                )

            st.subheader("📚 Explanation")
            st.write(response.output_text)

        except Exception:
            st.error(
                "Unable to generate an explanation. "
                "Please check your AI API configuration."
            )
